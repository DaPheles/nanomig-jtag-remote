#!/usr/bin/env bash
# Fetch the FPGA-Companion sources (submodule companion/FPGA-Companion: fork with the bulk SPI
# calls, branch pc-jtag) and its FreeRTOS-Kernel and u8g2 submodules.
# companion/linux/Makefile needs this once; remote.sh runs it automatically.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
fc="$here/companion/FPGA-Companion"
url=https://github.com/DaPheles/FPGA-Companion.git
branch=pc-jtag

if [ ! -f "$fc/src/main.c" ]; then
  if git -C "$here" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$here" submodule update --init companion/FPGA-Companion
  else                              # e.g. downloaded as a zip file
    git clone -b "$branch" "$url" "$fc"
  fi
fi
git -C "$fc" submodule update --init --depth 1 src/FreeRTOS-Kernel src/u8g2
echo "FPGA-Companion sources ready ($fc)"
