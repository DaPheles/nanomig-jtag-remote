/*
 * jtaglink - PC side of the JTAG Companion link (NanoMig misc/jtag_mcu.v, build option jtagmcu).
 *
 * Talks to the Tang Nano 20K's BL616 (FT2232 emulation, 0403:6010) with libusb directly,
 * drives JTAG through MPSSE and carries the FPGA Companion's SPI transactions as 16-bit
 * symbols on the FPGA's user register ER1 (IR 0x42). Same protocol and quirks as
 * tools/jtagmcu.py and tools/tangjtag.py.
 *
 * Operations are queued and sent in one JTAG scan (= one USB round trip, ~0.25 ms) when a
 * reply is needed or jl_flush() is called. Not thread safe: the caller serialises access.
 */
#ifndef JTAGLINK_H
#define JTAGLINK_H

#include <stdint.h>

#define JL_VERSION 2                 /* bridge version reported by the ID op */

int  jl_open(int verbose);           /* 0 = ok, else see jl_error() */
void jl_close(void);
const char *jl_error(void);

/* SPI level, as the Companion's mcu_hw_spi_begin / tx_u08 / end */
void jl_begin(void);                 /* queued */
void jl_end(void);                   /* queued */
void jl_write(uint8_t b);            /* queued, reply discarded */
void jl_read_into(uint8_t b, uint8_t *dest);  /* queued, reply stored at *dest on the next flush */
int  jl_xfer(uint8_t b);             /* queue + flush, returns the reply byte or -1 */
int  jl_flush(void);                 /* send everything queued; 0 = ok, -1 = error */

/* interrupt line of the core (sysctrl int_out_n, active low), from the last scan */
int  jl_irq(void);                   /* last known state, no USB traffic */
int  jl_poll(void);                  /* one status scan, returns irq (1 = pending) or -1 */

/* statistics */
extern unsigned long jl_scans, jl_symbols;

#endif
