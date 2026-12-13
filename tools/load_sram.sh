#!/usr/bin/env bash
# Load a bitstream into the FPGA's SRAM only (volatile). A power cycle restores the flashed core.
#   tools/load_sram.sh rtl/jtagtest/impl/pnr/jtagtest.fs
exec "$(dirname "$0")/../scripts/fpga.sh" sram "$@"
