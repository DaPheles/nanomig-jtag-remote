#!/usr/bin/env bash
# Put a bitstream into the Tang Nano 20K's FPGA.
#   scripts/fpga.sh sram  FILE.fs[.xz]   load into SRAM only (lost at power-off, for testing)
#   scripts/fpga.sh flash FILE.fs[.xz]   write to the SPI flash at offset 0 (replaces the core
#                                        that boots at power-up; Kickstart ROMs are not touched)
#   scripts/fpga.sh detect               read the JTAG chain (read-only)
# Uses openFPGALoader from the PATH, else the Docker image nanomig-dev (built from docker/).
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
mode=${1:-}; file=${2:-}

case "$mode" in
  sram|flash) [ -n "$file" ] && [ -f "$file" ] || { echo "usage: $0 sram|flash FILE.fs[.xz]"; exit 1; } ;;
  detect) ;;
  *) sed -n '2,7p' "$0"; exit 1 ;;
esac

tmp=""
if [[ "$file" == *.xz ]]; then
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  xz -dc "$file" > "$tmp/$(basename "${file%.xz}")"
  file="$tmp/$(basename "${file%.xz}")"
fi

args=(-b tangnano20k)
case "$mode" in
  flash)  args+=(-f) ;;
  detect) args+=(--detect) ;;
esac

if command -v openFPGALoader >/dev/null; then
  [ -n "$file" ] && args+=("$file")
  exec openFPGALoader "${args[@]}"
fi

command -v docker >/dev/null || { echo "need openFPGALoader (apt install openfpgaloader) or Docker"; exit 1; }
if ! docker image inspect nanomig-dev >/dev/null 2>&1; then
  echo "Building Docker image nanomig-dev (one-time) ..."
  docker build -t nanomig-dev "$here/docker"
fi
mount=()
if [ -n "$file" ]; then
  f=$(readlink -f "$file")
  mount=(-v "$(dirname "$f")":/b:ro); args+=("/b/$(basename "$f")")
fi
docker run --rm --privileged -v /dev:/dev "${mount[@]}" nanomig-dev openFPGALoader "${args[@]}"
