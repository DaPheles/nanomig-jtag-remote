/*
 * jtaglink.c - see jtaglink.h
 *
 * USB: libusb-1.0, FTDI vendor requests and MPSSE. Board quirks (measured, see
 * nanomig-jtag-remote/docs/PLAN.md):
 *  - the BL616 rejects MPSSE opcodes 0x2C/0x2E/0x8E; only 0x39 0x3B 0x4B 0x6B 0x86 0x80 0x85 0x87 used
 *  - it poses as a full-speed FT2232 but sends 512-byte packets (2 status bytes each)
 *  - latency timer 1 ms, else reads over ~512 bytes stall for 16 ms
 *  - TCK 6 MHz (divisor 0 on the 6 MHz base clock); bridge executes ~0.2 us after a symbol
 */
#include "jtaglink.h"

#include <libusb-1.0/libusb.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define VID 0x0403
#define PID 0x6010
#define IFACE 0                       /* channel A = JTAG */
#define ER1 0x42

#define SYM_NOP   0x0000
#define SYM_BEGIN 0x5100
#define SYM_END   0x5200
#define SYM_BYTE  0x5300
#define SYM_CLEAR 0x5400
#define SYM_ID    0x5F00
#define PAD       3                   /* replies show up two symbols after their op */
#define MAX_SYM   512                 /* symbols per scan */

unsigned long jl_scans, jl_symbols;

static libusb_context *ctx;
static libusb_device_handle *dev;
static uint8_t ep_in, ep_out;
static int maxpkt = 64;
static int verbose;
static char err[256];
static int count = -1;               /* last seen op count (4 bit) */
static int irq_state;

/* queue */
static uint16_t q_sym[MAX_SYM];
static uint8_t *q_dest[MAX_SYM];      /* per symbol: where its reply goes (BYTE/ID only) */
static int q_n;

static void seterr(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(err, sizeof(err), fmt, ap);
  va_end(ap);
  if (verbose) fprintf(stderr, "jtaglink: %s\n", err);
}

const char *jl_error(void) { return err; }

/* ---------------------------------------------------------------- USB / FTDI */
static int ftdi_ctrl(uint8_t req, uint16_t value) {
  int r = libusb_control_transfer(dev, 0x40, req, value, IFACE + 1, NULL, 0, 1000);
  if (r < 0) seterr("control request %02x failed: %s", req, libusb_error_name(r));
  return r;
}

static int usb_write(const uint8_t *buf, int len) {
  int done = 0;
  while (done < len) {
    int n = 0;
    int r = libusb_bulk_transfer(dev, ep_out, (uint8_t *)buf + done, len - done, &n, 1000);
    if (r < 0) { seterr("USB write: %s", libusb_error_name(r)); return -1; }
    done += n;
  }
  return 0;
}

/* drop whatever the adapter still has queued, e.g. from an interrupted earlier run */
static void drain(void) {
  static uint8_t buf[8192];
  int n, rounds = 0;
  while (libusb_bulk_transfer(dev, ep_in, buf, sizeof(buf), &n, 20) == 0 && n > 2 && ++rounds < 100)
    ;
}

/* read exactly len payload bytes, stripping the 2 status bytes of every packet */
static int usb_read(uint8_t *out, int len) {
  static uint8_t buf[8192];
  int got = 0, idle = 0;
  while (got < len) {
    int n = 0;
    int r = libusb_bulk_transfer(dev, ep_in, buf, sizeof(buf), &n, 1000);
    if (r < 0 && r != LIBUSB_ERROR_TIMEOUT) { seterr("USB read: %s", libusb_error_name(r)); return -1; }
    for (int off = 0; off < n; off += maxpkt) {
      int pl = (n - off < maxpkt ? n - off : maxpkt) - 2;
      if (pl <= 0) continue;
      if (got + pl > len) { seterr("USB read: %d unexpected bytes", got + pl - len); return -1; }
      memcpy(out + got, buf + off + 2, pl);
      got += pl;
    }
    if (n <= 2 && ++idle > 200) { seterr("USB read timeout (%d/%d bytes)", got, len); return -1; }
  }
  return 0;
}

/* ---------------------------------------------------------------- JTAG (as tools/tangjtag.py) */
static int put_tms(uint8_t *c, int bits, int n) {   /* clock n TMS bits, no read */
  c[0] = 0x4B; c[1] = n - 1; c[2] = bits & 0x7F;
  return 3;
}

/* Run-Test/Idle -> Shift-xR, shift nbits LSB first (last with TMS=1), -> Run-Test/Idle.
   ir: 1 = instruction register. tdo may be NULL. One USB write, one read. */
static int scan(int ir, const uint8_t *tdi, uint8_t *tdo, int nbits) {
  static uint8_t cmd[4 * MAX_SYM + 64], rd[4 * MAX_SYM + 16];
  int c = 0;
  int body = nbits - 1, nbytes = body / 8, rbits = body % 8;
  c += ir ? put_tms(cmd + c, 0x3, 4) : put_tms(cmd + c, 0x1, 3);   /* 1100 / 100 */
  if (nbytes) {
    cmd[c++] = 0x39; cmd[c++] = (nbytes - 1) & 0xFF; cmd[c++] = (nbytes - 1) >> 8;
    memcpy(cmd + c, tdi, nbytes); c += nbytes;
  }
  int bit = 8 * nbytes;
  if (rbits) {
    uint8_t v = 0;
    for (int i = 0; i < rbits; i++, bit++) if (tdi[bit / 8] >> (bit % 8) & 1) v |= 1 << i;
    cmd[c++] = 0x3B; cmd[c++] = rbits - 1; cmd[c++] = v;
  }
  int last = tdi[bit / 8] >> (bit % 8) & 1;
  cmd[c++] = 0x6B; cmd[c++] = 0x00; cmd[c++] = 0x01 | (last ? 0x80 : 0);
  c += put_tms(cmd + c, 0x1, 2);                                    /* Update, Idle */
  cmd[c++] = 0x87;
  int nread = nbytes + (rbits ? 1 : 0) + 1;
  /* No check for 0xFA ("bad command") here: the data itself may start with 0xFA. A rejected
     command shifts the reply stream, which the symbol checks in sym_scan() catch. */
  if (usb_write(cmd, c) < 0 || usb_read(rd, nread) < 0) return -1;
  if (tdo) {
    memset(tdo, 0, (nbits + 7) / 8);
    memcpy(tdo, rd, nbytes);
    bit = 8 * nbytes;
    if (rbits) {                                      /* bits arrive MSB aligned */
      uint8_t v = rd[nbytes] >> (8 - rbits);
      for (int i = 0; i < rbits; i++, bit++) if (v >> i & 1) tdo[bit / 8] |= 1 << (bit % 8);
    }
    if (rd[nread - 1] & 0x80) tdo[bit / 8] |= 1 << (bit % 8);
  }
  return 0;
}

/* ---------------------------------------------------------------- symbol protocol */
/* send syms (+PAD NOPs), deliver replies; returns number of replies or -1 */
static int sym_scan(const uint16_t *syms, uint8_t *const *dest, int n) {
  static uint8_t tx[2 * (MAX_SYM + PAD)], rx[2 * (MAX_SYM + PAD)];
  int total = n + PAD, replies = 0;
  for (int i = 0; i < total; i++) {
    uint16_t s = i < n ? syms[i] : SYM_NOP;
    tx[2 * i] = s & 0xFF; tx[2 * i + 1] = s >> 8;
  }
  if (scan(0, tx, rx, 16 * total) < 0) return -1;
  jl_scans++;
  jl_symbols += total;

  /* replies are matched by the count field, in op order */
  static int ops[MAX_SYM];           /* indices of the symbols that produce a reply */
  int want = 0;
  for (int i = 0; i < n; i++)
    if ((syms[i] & 0xFF00) == SYM_BYTE || (syms[i] & 0xFF00) == SYM_ID) ops[want++] = i;
  for (int i = 0; i < total; i++) {
    uint16_t s = rx[2 * i] | rx[2 * i + 1] << 8;
    if (s >> 14 != 2) { seterr("bad status symbol %04x at %d/%d", s, i, total); return -1; }
    int c = (s >> 8) & 0xF;
    if (c != count) {
      if (count >= 0 && c != ((count + 1) & 0xF)) {
        seterr("lost reply (count %d -> %d) at %d/%d", count, c, i, total);
        count = c;
        return -1;
      }
      count = c;
      if (replies >= want) { seterr("unexpected reply at %d/%d", i, total); return -1; }
      if (dest && dest[ops[replies]]) *dest[ops[replies]] = s & 0xFF;
      replies++;
    }
    if (i == total - 1) {
      irq_state = (s >> 12) & 1;
      if (s & 0x2000) { seterr("overrun: the FPGA missed a symbol"); return -1; }
    }
  }
  if (replies != want) { seterr("expected %d replies, got %d", want, replies); return -1; }
  return replies;
}

/* after a failed scan: drop stale USB data and learn the FPGA's op count again */
static void resync(void) {
  drain();
  static uint8_t tx[2 * PAD], rx[2 * PAD];
  for (int i = 0; i < PAD; i++) { tx[2 * i] = SYM_NOP & 0xFF; tx[2 * i + 1] = SYM_NOP >> 8; }
  if (scan(0, tx, rx, 16 * PAD) == 0) {
    uint16_t s = rx[2 * PAD - 2] | rx[2 * PAD - 1] << 8;
    if (s >> 14 == 2) count = (s >> 8) & 0xF;
  }
}

int jl_flush(void) {
  int r = 0;
  if (!dev) { seterr("not open"); return -1; }
  if (q_n && sym_scan(q_sym, q_dest, q_n) < 0) {
    r = -1;
    char keep[sizeof err];
    memcpy(keep, err, sizeof err);    /* report the first error, not the resync's */
    resync();
    memcpy(err, keep, sizeof err);
  }
  q_n = 0;
  return r;
}

static void queue(uint16_t s, uint8_t *dest) {
  if (q_n == MAX_SYM) jl_flush();
  q_sym[q_n] = s;
  q_dest[q_n] = dest;
  q_n++;
}

void jl_begin(void) { queue(SYM_BEGIN, NULL); }
void jl_end(void) { queue(SYM_END, NULL); }
void jl_write(uint8_t b) { queue(SYM_BYTE | b, NULL); }
void jl_read_into(uint8_t b, uint8_t *dest) { queue(SYM_BYTE | b, dest); }

int jl_xfer(uint8_t b) {
  uint8_t r = 0;
  queue(SYM_BYTE | b, &r);
  return jl_flush() < 0 ? -1 : r;
}

int jl_irq(void) { return irq_state; }

int jl_poll(void) {
  if (jl_flush() < 0) return -1;
  if (sym_scan(NULL, NULL, 0) < 0) { resync(); return -1; }
  return irq_state;
}

/* ---------------------------------------------------------------- open / close */
static int find_endpoints(libusb_device *d) {
  struct libusb_config_descriptor *cfg;
  if (libusb_get_active_config_descriptor(d, &cfg) < 0) return -1;
  const struct libusb_interface_descriptor *id = &cfg->interface[IFACE].altsetting[0];
  for (int i = 0; i < id->bNumEndpoints; i++) {
    const struct libusb_endpoint_descriptor *e = &id->endpoint[i];
    if ((e->bmAttributes & 3) != LIBUSB_TRANSFER_TYPE_BULK) continue;
    if (e->bEndpointAddress & 0x80) { ep_in = e->bEndpointAddress; maxpkt = e->wMaxPacketSize; }
    else ep_out = e->bEndpointAddress;
  }
  libusb_free_config_descriptor(cfg);
  return ep_in && ep_out ? 0 : -1;
}

int jl_open(int verb) {
  verbose = verb;
  count = -1;
  q_n = 0;
  int r = libusb_init(&ctx);
  if (r < 0) { seterr("libusb_init: %s", libusb_error_name(r)); return -1; }
  dev = libusb_open_device_with_vid_pid(ctx, VID, PID);
  if (!dev) {
    seterr("Tang Nano 20K (0403:6010) not found or no permission (udev rule?)");
    libusb_exit(ctx); ctx = NULL;
    return -1;
  }
  libusb_set_auto_detach_kernel_driver(dev, 1);
  if ((r = libusb_claim_interface(dev, IFACE)) < 0) {
    seterr("claim interface: %s (is another program using the board?)", libusb_error_name(r));
    goto fail;
  }
  if (find_endpoints(libusb_get_device(dev)) < 0) { seterr("no bulk endpoints"); goto fail; }

  /* same sequence as pyftdi's open_mpsse */
  if (ftdi_ctrl(0x00, 0) < 0) goto fail;                  /* reset */
  if (ftdi_ctrl(0x09, 1) < 0) goto fail;                  /* latency timer 1 ms */
  if (ftdi_ctrl(0x0B, 0x0000) < 0) goto fail;             /* bitmode reset */
  if (ftdi_ctrl(0x00, 1) < 0 || ftdi_ctrl(0x00, 2) < 0) goto fail;   /* purge rx/tx */
  if (ftdi_ctrl(0x06, 0) < 0 || ftdi_ctrl(0x07, 0) < 0) goto fail;   /* no event/error char */
  if (ftdi_ctrl(0x0B, 0x0200 | 0x0B) < 0) goto fail;      /* MPSSE, TCK TDI TMS out */
  drain();
  {
    const uint8_t init[] = { 0x86, 0x00, 0x00,            /* TCK divisor 0: 6 MHz */
                             0x80, 0x08, 0x0B,            /* TMS=1, directions */
                             0x85,                        /* no loopback */
                             0xAB, 0x87 };                /* bogus command: expect FA AB */
    uint8_t rd[2];
    if (usb_write(init, sizeof(init)) < 0 || usb_read(rd, 2) < 0) goto fail;
    if (rd[0] != 0xFA || rd[1] != 0xAB) { seterr("MPSSE sync failed (%02x %02x)", rd[0], rd[1]); goto fail; }
  }

  /* TAP reset, IR = ER1 */
  {
    uint8_t c[6];
    put_tms(c, 0x1F, 6);                                  /* 5x1 -> TLR, 0 -> Idle */
    c[3] = 0x87;
    if (usb_write(c, 4) < 0) goto fail;
    uint8_t ir = ER1, dummy;
    if (scan(1, &ir, &dummy, 8) < 0) goto fail;
  }

  /* identify the bridge: 4 NOPs */
  {
    uint8_t tx[8] = {0}, rx[8];
    if (scan(0, tx, rx, 64) < 0) goto fail;
    if (rx[0] == 0xA5) { seterr("the FPGA runs the jtaghid core (keyboard/mouse only), not jtagmcu"); goto fail; }
    if (rx[7] >> 6 != 2) { seterr("no JTAG Companion bridge in the FPGA (status %02x%02x)", rx[7], rx[6]); goto fail; }
    count = rx[7] & 0xF;
  }
  {
    uint16_t s[2] = { SYM_CLEAR, SYM_ID };
    uint8_t v = 0;
    uint8_t *d[2] = { NULL, &v };
    if (sym_scan(s, d, 2) != 1) goto fail;
    if (v != JL_VERSION) { seterr("bridge version %d, expected %d", v, JL_VERSION); goto fail; }
  }
  return 0;

fail:
  jl_close();
  return -1;
}

void jl_close(void) {
  if (dev) {
    q_n = 0;
    uint8_t c[4];
    put_tms(c, 0x1F, 6);
    c[3] = 0x87;
    usb_write(c, 4);
    libusb_release_interface(dev, IFACE);
    libusb_close(dev);
    dev = NULL;
  }
  if (ctx) { libusb_exit(ctx); ctx = NULL; }
}
