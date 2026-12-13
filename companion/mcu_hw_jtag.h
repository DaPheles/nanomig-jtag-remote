/* PC (JTAG) implementation of the FPGA Companion's SPI functions, see mcu_hw_jtag.c */
#ifndef MCU_HW_JTAG_H
#define MCU_HW_JTAG_H

/* the Companion's own interface (mcu_hw.h) */
void mcu_hw_spi_begin(void);
unsigned char mcu_hw_spi_tx_u08(unsigned char b);
void mcu_hw_spi_end(void);

/* additions for bulk transfers inside one begin/end */
void mcu_hw_spi_tx_buf(const unsigned char *buf, int len);              /* replies ignored */
void mcu_hw_spi_rx_buf(unsigned char *buf, int len, unsigned char fill);  /* sends fill bytes */

/* interrupt line (sysctrl int_out_n), polled: 1 = pending */
int mcu_hw_jtag_irq_poll(void);

void mcu_hw_jtag_set_lock(void (*lock)(void), void (*unlock)(void));
unsigned long mcu_hw_jtag_errors(void);

#endif
