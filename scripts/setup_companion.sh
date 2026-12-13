#!/usr/bin/env bash
# Fetch the FPGA-Companion sources (git submodule companion/FPGA-Companion, plus its
# FreeRTOS-Kernel and u8g2 submodules) and apply the PC patch. companion/linux/Makefile
# needs this once; remote.sh runs it automatically.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
fc="$here/companion/FPGA-Companion"
patch="$here/companion/linux/fpga-companion-bulk-spi.patch"
url=https://github.com/MiSTle-Dev/FPGA-Companion.git
pin=4e42c616c25bfb1717569cbc28de0538c34fc9c2   # tested upstream commit (= the submodule's)

if [ ! -f "$fc/src/main.c" ]; then
  if git -C "$here" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$here" submodule update --init companion/FPGA-Companion
  else                              # e.g. downloaded as a zip file
    git clone "$url" "$fc"
    git -C "$fc" checkout "$pin"
  fi
fi
git -C "$fc" submodule update --init --depth 1 src/FreeRTOS-Kernel src/u8g2
if git -C "$fc" apply --reverse --check "$patch" 2>/dev/null; then
  echo "FPGA-Companion: patch already applied"
else
  git -C "$fc" apply "$patch"
  echo "FPGA-Companion: patch applied"
fi
