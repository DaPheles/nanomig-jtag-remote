/* board.h - FPGA Companion running on a Linux PC, talking to NanoMig over JTAG */
#ifndef BOARD_H
#define BOARD_H

#define BOARD_NAME "PC via JTAG"
#define FPGA_BOOT_TIMEOUT 5000    /* give the FPGA 5 seconds to answer */
#define MCU_HW_SPI_BULK           /* mcu_hw_spi_tx_buf/rx_buf: one USB round trip per buffer */

#endif
