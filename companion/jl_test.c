/*
 * jl_test - hardware test for jtaglink + mcu_hw_jtag (needs the jtagmcu core in the FPGA).
 * All transfers use the FPGA Companion's own call sequences (sysctrl.c, osd_u8g2.c).
 *
 *   jl_test status        Companion boot handshake (expects 5C 42)
 *   jl_test osd           OSD test picture "C LINK OK" (HDMI)
 *   jl_test osd off
 *   jl_test bench         speed: per-byte (unmodified Companion code) vs bulk
 *   jl_test irq           show the interrupt line for 5 s
 */
#include "jtaglink.h"
#include "mcu_hw_jtag.h"

#include <stdio.h>
#include <string.h>
#include <time.h>

#define SPI_TARGET_SYS 0
#define SPI_SYS_STATUS 0
#define SPI_TARGET_OSD 2
#define SPI_OSD_ENABLE 1
#define SPI_OSD_WRITE  2

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec * 1e-9;
}

/* sysctrl.c: sys_status_is_valid() */
static int sys_status(int quiet) {
  mcu_hw_spi_begin();
  mcu_hw_spi_tx_u08(SPI_TARGET_SYS);
  mcu_hw_spi_tx_u08(SPI_SYS_STATUS);
  mcu_hw_spi_tx_u08(0);
  unsigned char b0 = mcu_hw_spi_tx_u08(0);
  unsigned char b1 = mcu_hw_spi_tx_u08(0);
  unsigned char core_id = mcu_hw_spi_tx_u08(0);
  unsigned char coldboot = mcu_hw_spi_tx_u08(0);
  mcu_hw_spi_end();
  if (!quiet)
    printf("status %02x %02x, core id %d, coldboot %d -> %s\n", b0, b1, core_id, coldboot,
           (b0 == 0x5c && b1 == 0x42) ? "OK" : "UNEXPECTED");
  return b0 == 0x5c && b1 == 0x42;
}

static void osd_enable(int en) {                      /* osd_u8g2.c: osd_enable() */
  mcu_hw_spi_begin();
  mcu_hw_spi_tx_u08(SPI_TARGET_OSD);
  mcu_hw_spi_tx_u08(SPI_OSD_ENABLE);
  mcu_hw_spi_tx_u08(en);
  mcu_hw_spi_end();
}

/* one row of 16 tiles; bulk = use mcu_hw_spi_tx_buf instead of the per-byte loop */
static void osd_row(int row, const unsigned char *data, int bulk) {
  mcu_hw_spi_begin();
  mcu_hw_spi_tx_u08(SPI_TARGET_OSD);
  mcu_hw_spi_tx_u08(SPI_OSD_WRITE);
  mcu_hw_spi_tx_u08(row << 4);
  if (bulk) mcu_hw_spi_tx_buf(data, 128);
  else for (int i = 0; i < 128; i++) mcu_hw_spi_tx_u08(data[i]);
  mcu_hw_spi_end();
}

/* 5x7 font, columns LSB = top, for the few characters needed */
static const struct { char c; unsigned char col[5]; } font[] = {
  {'C', {0x3E, 0x41, 0x41, 0x41, 0x22}}, {'L', {0x7F, 0x40, 0x40, 0x40, 0x40}},
  {'I', {0x00, 0x41, 0x7F, 0x41, 0x00}}, {'N', {0x7F, 0x04, 0x08, 0x10, 0x7F}},
  {'K', {0x7F, 0x08, 0x14, 0x22, 0x41}}, {'O', {0x3E, 0x41, 0x41, 0x41, 0x3E}},
  {' ', {0, 0, 0, 0, 0}},
};

static void draw(unsigned char fb[8][128], int scale, int x, int y, const char *s) {
  for (; *s; s++, x += 6 * scale)
    for (unsigned f = 0; f < sizeof(font) / sizeof(font[0]); f++) {
      if (font[f].c != *s) continue;
      for (int cx = 0; cx < 5 * scale; cx++)
        for (int cy = 0; cy < 7 * scale; cy++)
          if (font[f].col[cx / scale] >> (cy / scale) & 1) {
            int px = x + cx, py = y + cy;
            if (px < 128 && py < 64) fb[py / 8][px] |= 1 << (py % 8);
          }
    }
}

static void picture(unsigned char fb[8][128]) {
  memset(fb, 0, 8 * 128);
  for (int x = 0; x < 128; x++) { fb[0][x] |= 0x01; fb[7][x] |= 0x80; }
  for (int r = 0; r < 8; r++) { fb[r][0] = 0xFF; fb[r][127] = 0xFF; }
  draw(fb, 2, 10, 10, "C LINK");
  draw(fb, 3, 40, 34, "OK");
}

int main(int argc, char **argv) {
  const char *cmd = argc > 1 ? argv[1] : "status";
  if (jl_open(0) < 0) {
    fprintf(stderr, "error: %s\n", jl_error());
    return 1;
  }
  int rc = 0;
  if (!strcmp(cmd, "status")) {
    rc = !sys_status(0);
  } else if (!strcmp(cmd, "osd")) {
    if (argc > 2 && !strcmp(argv[2], "off")) osd_enable(0);
    else {
      unsigned char fb[8][128];
      picture(fb);
      for (int r = 0; r < 8; r++) osd_row(r, fb[r], 1);
      osd_enable(1);
    }
    printf("done\n");
  } else if (!strcmp(cmd, "bench")) {
    int n = 200, ok = 0;
    double t = now();
    for (int i = 0; i < n; i++) ok += sys_status(1);
    t = now() - t;
    printf("Companion status handshake: %.2f ms each (%d/%d OK, 7 round trips each)\n", t / n * 1000, ok, n);
    unsigned char fb[8][128];
    picture(fb);
    t = now();
    for (int r = 0; r < 8; r++) osd_row(r, fb[r], 0);
    printf("full OSD redraw, per-byte like the Companion: %.1f ms\n", (now() - t) * 1000);
    t = now();
    for (int r = 0; r < 8; r++) osd_row(r, fb[r], 1);
    printf("full OSD redraw, bulk: %.1f ms\n", (now() - t) * 1000);
    unsigned char sec[512];
    t = now();
    mcu_hw_spi_begin();
    mcu_hw_spi_tx_u08(SPI_TARGET_SYS);
    mcu_hw_spi_rx_buf(sec, 512, 0);
    mcu_hw_spi_end();
    t = now() - t;
    printf("512-byte read (bulk): %.1f ms (%.0f KiB/s)\n", t * 1000, 512 / t / 1024);
  } else if (!strcmp(cmd, "irq")) {
    int last = -1;
    for (double end = now() + 5; now() < end;) {
      int i = mcu_hw_jtag_irq_poll();
      if (i != last) printf("%.3f irq %s\n", now(), i ? "pending" : "idle");
      last = i;
    }
  } else {
    fprintf(stderr, "usage: jl_test status|osd [off]|bench|irq\n");
    rc = 2;
  }
  if (mcu_hw_jtag_errors()) { printf("%lu link errors\n", mcu_hw_jtag_errors()); rc = 1; }
  printf("%lu scans, %lu symbols\n", jl_scans, jl_symbols);
  jl_close();
  return rc;
}
