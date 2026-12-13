#!/usr/bin/env bash
# Start the NanoMig remote: this PC is the Amiga's keyboard, mouse and joystick and runs the
# FPGA Companion (SD card, floppies, F12 menu) over the Tang's USB-C cable via JTAG.
# Needs the jtagmcu core in the FPGA's flash (see README.md: scripts/fpga.sh flash ...).
#   ./remote.sh                 start (the Amiga resets, as at power-up)
#   ./remote.sh --no-companion  keyboard/mouse/joystick only, no SD card/menu (no reset)
#   --load                      first load the jtag core into the FPGA's SRAM only (lost at power-off)
#   ./remote.sh --dry-run       no board needed; other options: ./remote.sh --help
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
pnr="$here/../NanoMig/src/impl/pnr"
py="$here/.venv/bin/python"
companion_dir="$here/companion/linux"
companion_bin="$companion_dir/nanomig-companion"
companion_log="$companion_dir/companion.log"

load=0 companion=1 args=()
for a in "$@"; do
  case "$a" in
    --load) load=1 ;;
    --companion) companion=1 ;;
    --no-companion) companion=0 ;;
    *) args+=("$a") ;;
  esac
done

if [ ! -x "$py" ]; then
  echo "Creating Python environment ..."
  python3 -m venv "$here/.venv"
  "$here/.venv/bin/pip" install -q -r "$here/requirements.txt"
fi

if [ $load = 1 ]; then
  core="$pnr/nanomig_tang_nano20k_aga_jtagmcu.fs"
  [ -f "$core" ] || core="$here/prebuilt/nanomig_tang_nano20k_aga_jtagmcu.fs.xz"
  [ -f "$core" ] || { echo "core not found (build: scripts/build_core.sh nano20k aga jtagmcu)"; exit 1; }
  "$here/tools/load_sram.sh" "$core"
  sleep 2
fi

hw=1
for a in "${args[@]}"; do case "$a" in --dry-run|-h|--help) hw=0 ;; esac; done
if [ $hw = 1 ]; then
  dev=$(lsusb -d 0403:6010 | awk '{print "/dev/bus/usb/"$2"/"substr($4,1,3)}' | head -1)
  if [ -z "$dev" ]; then
    echo "Tang Nano 20K (0403:6010) not found - is it plugged in?"; exit 1
  fi
  if [ ! -w "$dev" ]; then
    echo "No access to $dev. Install the udev rule once, then replug the board:"
    echo "  sudo cp $here/udev/60-tang-nano20k.rules /etc/udev/rules.d/ && sudo udevadm control --reload"
    exit 1
  fi
fi

if [ $companion = 0 ] || [ $hw = 0 ]; then
  [ $companion = 1 ] && args+=(--companion)
  exec "$py" "$here/tools/nanomig_remote.py" "${args[@]}"
fi

# ---- with the Companion running on this PC ------------------------------------------------
[ -f "$here/companion/FPGA-Companion/src/FreeRTOS-Kernel/tasks.c" ] || "$here/scripts/setup_companion.sh"
if [ ! -x "$companion_bin" ] || [ -n "$(find "$here/companion" -name '*.[ch]' -newer "$companion_bin" -not -path '*/build/*' | head -1)" ]; then
  echo "Building the Companion (companion/linux) ..."
  make -C "$companion_dir" -j"$(nproc)" -s >/dev/null || { echo "build failed (needs gcc, make and libusb-1.0-0-dev)"; exit 1; }
fi

"$companion_bin" >"$companion_log" 2>&1 &
cpid=$!
trap 'kill $cpid 2>/dev/null; wait $cpid 2>/dev/null' EXIT

# wait until it is up (or gone)
for _ in $(seq 100); do
  grep -q "Entering main loop\|FPGA not ready" "$companion_log" && break
  kill -0 $cpid 2>/dev/null || break
  sleep 0.1
done
if ! kill -0 $cpid 2>/dev/null || ! grep -q "Entering main loop" "$companion_log"; then
  echo "The Companion did not start. Its log ($companion_log):"
  sed 's/\x1b\[[0-9;]*m//g' "$companion_log" | tail -15
  grep -q "jtaghid core\|no JTAG Companion bridge" "$companion_log" &&
    echo "-> the FPGA does not run the jtagmcu core: scripts/fpga.sh flash prebuilt/nanomig_tang_nano20k_aga_jtagmcu.fs.xz"
  exit 1
fi
echo "Companion running (log: $companion_log)"

"$py" "$here/tools/nanomig_remote.py" --companion "${args[@]}"
