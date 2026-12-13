/*
 * mcu_hw_jtag.c - SPI part of the FPGA Companion's hardware layer (mcu_hw.h) for a PC,
 * on top of jtaglink (JTAG to NanoMig's jtag_mcu bridge).
 *
 * mcu_hw_spi_tx_u08() has to return the reply synchronously, so each call is one USB
 * round trip (~0.25 ms). Bulk loops can use mcu_hw_spi_tx_buf() / mcu_hw_spi_rx_buf()
 * instead (one round trip for the whole buffer).
 *
 * Locking: the Companion runs several tasks; mcu_hw_jtag_set_lock() installs the RTOS
 * lock (the BL616 port uses a FreeRTOS semaphore in spi_begin/spi_end).
 */
#include "mcu_hw_jtag.h"
#include "jtaglink.h"

#include <stdio.h>

static void nolock(void) {}
static void (*lock)(void) = nolock, (*unlock)(void) = nolock;
static unsigned long errors;

void mcu_hw_jtag_set_lock(void (*l)(void), void (*u)(void)) {
  lock = l ? l : nolock;
  unlock = u ? u : nolock;
}

static void report(const char *where) {
  if (errors++ < 20) fprintf(stderr, "mcu_hw_jtag: %s: %s\n", where, jl_error());
}

unsigned long mcu_hw_jtag_errors(void) { return errors; }

void mcu_hw_spi_begin(void) {
  lock();
  jl_begin();
}

unsigned char mcu_hw_spi_tx_u08(unsigned char b) {
  int r = jl_xfer(b);
  if (r < 0) { report("tx_u08"); return 0; }
  return r;
}

void mcu_hw_spi_end(void) {
  jl_end();
  if (jl_flush() < 0) report("spi_end");
  unlock();
}

void mcu_hw_spi_tx_buf(const unsigned char *buf, int len) {
  for (int i = 0; i < len; i++) jl_write(buf[i]);      /* flushed by the next read or spi_end */
}

void mcu_hw_spi_rx_buf(unsigned char *buf, int len, unsigned char fill) {
  for (int i = 0; i < len; i++) jl_read_into(fill, &buf[i]);
  if (jl_flush() < 0) report("rx_buf");
}

int mcu_hw_jtag_irq_poll(void) {
  lock();
  int r = jl_poll();
  unlock();
  if (r < 0) report("irq poll");
  return r > 0;
}
