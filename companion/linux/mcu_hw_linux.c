/*
 * mcu_hw_linux.c - hardware layer (mcu_hw.h) of the FPGA Companion for a Linux PC.
 *
 * The Companion runs unchanged on the FreeRTOS POSIX port. Instead of an SPI bus it reaches
 * the FPGA through the Tang Nano 20K's BL616 in debugger mode and NanoMig's jtag_mcu bridge
 * (../jtaglink.c, ../mcu_hw_jtag.c). Differences to a real MCU:
 *
 *  - The FPGA's interrupt line is polled over JTAG by irq_task (every POLL_MS) instead of a
 *    GPIO interrupt. As on the BL616 it is level triggered and disarmed until the main task
 *    calls mcu_hw_irq_ack().
 *  - There is no USB host. Keyboard, mouse and joystick events come as small UDP packets
 *    from the PC front end (tools/nanomig_remote.py --companion) on 127.0.0.1:PORT and are
 *    fed into the Companion's own HID code (kbd_parse, mouse_parse, hid_joystick_push), so
 *    the menu hotkey, key mapping and OSD navigation work as with a USB keyboard.
 *  - mcu_hw_reset() restarts the program.
 *
 * Packets (first byte = type):
 *   'K' + 8 bytes   USB boot keyboard report (modifiers, 0, six usage codes)
 *   'M' + 4 bytes   mouse: buttons, dx, dy, wheel (signed)
 *   'J' + 5 bytes   joystick: index, state (bits 0-3 RLDU, 4-7 fire), ax, ay, extra buttons
 *   'R'             release everything (front end lost focus or quits)
 */
#include <FreeRTOS.h>
#include <task.h>
#include <semphr.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <errno.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <netinet/in.h>

#include "mcu_hw.h"
#include "hid.h"
#include "hidparser.h"
#include "config.h"
#include "debug.h"
#include "../jtaglink.h"
#include "../mcu_hw_jtag.h"

#define POLL_MS   2          /* irq poll period */
#define INPUT_MS  1          /* input socket poll period */

/* settings from the environment, so the Companion's own main() can stay as it is */
static int udp_port = 5577;          /* NANOMIG_UDP_PORT */
static int verbose;                  /* NANOMIG_VERBOSE */

extern TaskHandle_t com_task_handle;

/* ------------------------------------------------------------------------------------------ */
/* info                                                                                       */

const char *mcu_get_info(int index) {
  static char gcc_version[32];
  if (index == 0) return BOARD_NAME;
  if (index == 1) return "FreeRTOS POSIX";
  if (index == 2) {
    snprintf(gcc_version, sizeof gcc_version, "GCC %d.%d.%d", __GNUC__, __GNUC_MINOR__, __GNUC_PATCHLEVEL__);
    return gcc_version;
  }
  return NULL;
}

/* ------------------------------------------------------------------------------------------ */
/* SPI lock: a FreeRTOS mutex, a pthread mutex would block the scheduler's threads            */

static SemaphoreHandle_t spi_sem;
static void spi_lock(void)   { xSemaphoreTake(spi_sem, portMAX_DELAY); }
static void spi_unlock(void) { xSemaphoreGive(spi_sem); }

/* ------------------------------------------------------------------------------------------ */
/* interrupt                                                                                  */

static volatile int irq_armed;

void mcu_hw_irq_ack(void) { irq_armed = 1; }

static void irq_task(__attribute__((unused)) void *p) {
  unsigned long last_err = 0;
  for (;;) {
    vTaskDelay(pdMS_TO_TICKS(POLL_MS));
    if (!irq_armed || !com_task_handle) continue;
    if (mcu_hw_jtag_irq_poll()) {
      irq_armed = 0;
      if (verbose) debugf("FPGA interrupt");
      xTaskNotifyGive(com_task_handle);
    }
    unsigned long e = mcu_hw_jtag_errors();
    if (e != last_err && e >= 20) {
      fatal_debugf("JTAG link keeps failing (%lu errors), is the board still connected?", e);
      vTaskDelay(pdMS_TO_TICKS(1000));
    }
    last_err = e;
  }
}

/* ------------------------------------------------------------------------------------------ */
/* input from the PC front end                                                                */

static int input_fd = -1;
static volatile int input_seen;

static hid_report_t kbd_report, mouse_report;
static struct hid_kbd_state_S kbd_state;
static struct hid_mouse_state_S mouse_state;

static void reports_init(void) {
  memset(&kbd_report, 0, sizeof kbd_report);
  kbd_report.type = REPORT_TYPE_KEYBOARD;
  kbd_report.report_size = 8;

  /* boot protocol mouse: buttons in byte 0, three signed 8 bit axes */
  memset(&mouse_report, 0, sizeof mouse_report);
  mouse_report.type = REPORT_TYPE_MOUSE;
  mouse_report.report_size = 4;
  for (int i = 0; i < 3; i++) {
    mouse_report.joystick_mouse.axis[i].offset = 8 * (i + 1);
    mouse_report.joystick_mouse.axis[i].size = 8;
    mouse_report.joystick_mouse.axis[i].index = i;
    mouse_report.joystick_mouse.axis[i].logical.min = (uint16_t)-127;
    mouse_report.joystick_mouse.axis[i].logical.max = 127;
    mouse_report.joystick_mouse.button[i].byte_offset = 0;
    mouse_report.joystick_mouse.button[i].bitmask = 1 << i;
  }
}

static void input_packet(const unsigned char *b, int n) {
  input_seen = 1;
  switch (b[0]) {
  case 'K':
    if (n == 9) kbd_parse(&kbd_report, &kbd_state, b + 1, 8);
    break;
  case 'M':
    if (n == 5) mouse_parse(&mouse_report, &mouse_state, b + 1, 4);
    break;
  case 'J':
    if (n == 6) hid_joystick_push(b[1], b[2], b[3], b[4], b[5]);
    break;
  case 'R':
    kbd_release_all(&kbd_state);
    break;
  default:
    break;
  }
}

static void input_task(__attribute__((unused)) void *p) {
  reports_init();
  for (;;) {
    unsigned char buf[64];
    int n;
    while ((n = recv(input_fd, buf, sizeof buf, MSG_DONTWAIT)) > 0)
      input_packet(buf, n);
    vTaskDelay(pdMS_TO_TICKS(INPUT_MS));
  }
}

static int input_open(void) {
  input_fd = socket(AF_INET, SOCK_DGRAM, 0);
  if (input_fd < 0) { perror("socket"); return -1; }
  struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(udp_port) };
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (bind(input_fd, (struct sockaddr *)&a, sizeof a) < 0) {
    fprintf(stderr, "cannot listen on udp 127.0.0.1:%d: %s\n", udp_port, strerror(errno));
    return -1;
  }
  return 0;
}

bool mcu_hw_hid_present(void) { return input_seen; }

void mcu_hw_kbd_leds(uint8_t leds) {
  if (verbose) debugf("keyboard leds %x", leds);
}

/* ------------------------------------------------------------------------------------------ */
/* init / main loop                                                                           */

void mcu_hw_init(void) {
  setvbuf(stdout, NULL, _IOLBF, 0);
  if (getenv("NANOMIG_UDP_PORT")) udp_port = atoi(getenv("NANOMIG_UDP_PORT"));
  if (getenv("NANOMIG_VERBOSE")) verbose = atoi(getenv("NANOMIG_VERBOSE"));

  /* libusb starts its own threads. They must never take the scheduler's SIGALRM tick, so
     they are created with all signals blocked (the FreeRTOS threads unblock it themselves). */
  sigset_t all, old;
  sigfillset(&all);
  sigdelset(&all, SIGINT);
  pthread_sigmask(SIG_SETMASK, &all, &old);
  int r = jl_open(verbose);
  pthread_sigmask(SIG_SETMASK, &old, NULL);
  if (r) {
    fprintf(stderr, "JTAG link: %s\n", jl_error());
    exit(1);
  }
  if (input_open()) exit(1);

  spi_sem = xSemaphoreCreateMutex();
  mcu_hw_jtag_set_lock(spi_lock, spi_unlock);

  xTaskCreate(irq_task, "irq poll", 4096, NULL, CONFIG_MAX_PRIORITY - 2, NULL);
  xTaskCreate(input_task, "input", 4096, NULL, CONFIG_MAX_PRIORITY - 4, NULL);
}

void mcu_hw_main_loop(void) {
  vTaskStartScheduler();
}

void mcu_hw_reset(void) {
  debugf("HW reset: restarting");
  jl_close();
  char *argv[] = { "/proc/self/exe", NULL };
  execv(argv[0], argv);
  perror("execv");
  exit(1);
}

/* ------------------------------------------------------------------------------------------ */
/* things a PC does not have                                                                  */

void mcu_hw_usb_sector_read(__attribute__((unused)) void *buffer, __attribute__((unused)) int sector,
                            __attribute__((unused)) int count) { }
bool mcu_hw_usb_msc_present(void) { return false; }
void mcu_hw_upload_core(__attribute__((unused)) char *name) { debugf("core upload not supported"); }
void mcu_hw_port_byte(__attribute__((unused)) unsigned char b) { }

void mcu_hw_wifi_init(void) { }
void mcu_hw_wifi_scan(void) { }
bool mcu_hw_wifi_connect(__attribute__((unused)) char *ssid, __attribute__((unused)) char *key) { return false; }
void mcu_hw_tcp_connect(__attribute__((unused)) char *ip, __attribute__((unused)) int port) { }
void mcu_hw_tcp_disconnect(void) { }
bool mcu_hw_tcp_data(__attribute__((unused)) unsigned char byte) { return false; }
void mcu_hw_wifi_drop(void) { }
void mcu_hw_asix_start(void) { }
char mcu_hw_wifi_scan_start(__attribute__((unused)) mcu_hw_wifi_scan_cb_func cb) { return 0; }

/* network services of the MCU builds */
void telnetd_init(void) { }
void ftpd_init(void) { }

/* FreeRTOS hooks needed by the POSIX port with this config: none */
