#!/usr/bin/env bash
# Build a NanoMig bitstream with Gowin EDA inside the nanomig-gowin container.
#   ./build_core.sh                 -> nano20k aga (default)
#   ./build_core.sh nano20k         -> std core
#   ./build_core.sh nano20k aga jtagmcu -> the core for remote.sh
#   ./build_core.sh jtagtest_pads   -> minimal GW_JTAG test design, JTAG pads as top-level ports (M2, primary)
#   ./build_core.sh jtagtest        -> same, pads left unconnected (M2 fallback)
# NanoMig comes from the submodule NanoMig/ (fork with the JTAG bridge, branch jtag-bridge).
# Output: NanoMig/src/impl/pnr/nanomig_tang_nano20k_aga.{fs,bin} (or rtl/<design>/impl/pnr/...)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
GOWIN="$(readlink -f "$HOME/gowin/current")"
[[ -d "$GOWIN" ]] || { echo "Gowin EDA not installed - run install_gowin.sh first" >&2; exit 1; }
GW_BIN=$(dirname "$(find "$GOWIN" -path '*/IDE/bin/gw_sh' -type f -print -quit)")
args=("$@"); [[ ${#args[@]} -eq 0 ]] && args=(nano20k aga)
[[ -f "$ROOT/NanoMig/src/build.sh" || -f "$ROOT/rtl/${args[0]}/build.tcl" ]] ||
  git -C "$ROOT" submodule update --init NanoMig
docker image inspect nanomig-gowin >/dev/null 2>&1 || docker build -t nanomig-gowin "$HERE/../docker/gowin"

run() {
  docker run --rm -t -u "$(id -u):$(id -g)" -e HOME=/tmp \
    -v "$GOWIN":"$GOWIN":ro -v "$ROOT":"$ROOT" -w "$1" \
    -e PATH="$GW_BIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    -e LD_LIBRARY_PATH="$GW_BIN/../lib" \
    -e LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 \
    nanomig-gowin "${@:2}"
}

if [[ -f "$ROOT/rtl/${args[0]}/build.tcl" ]]; then
  run "$ROOT/rtl/${args[0]}" gw_sh build.tcl
else
  run "$ROOT/NanoMig/src" bash -e ./build.sh "${args[@]}"
fi
