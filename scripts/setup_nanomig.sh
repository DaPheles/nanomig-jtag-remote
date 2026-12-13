#!/usr/bin/env bash
# Get the NanoMig sources next to this repo (../NanoMig) and apply the JTAG bridge patch, so
# that scripts/build_core.sh can build the jtagmcu core. Only needed to build the core
# yourself; a prebuilt bitstream is in prebuilt/.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
nm="$here/../NanoMig"
patch="$here/nanomig/nanomig-jtag-bridge.patch"
base=645a907ea29e66a28c4f7b7fb9e32d44c0f6d2a1   # NanoMig commit the patch was made against

if [ ! -d "$nm/.git" ]; then
  git clone https://github.com/MiSTle-Dev/NanoMig.git "$nm"
  git -C "$nm" checkout -b jtag-bridge "$base"
fi
if git -C "$nm" apply --reverse --check "$patch" 2>/dev/null; then
  echo "NanoMig: JTAG bridge patch already applied ($nm)"
else
  git -C "$nm" apply "$patch"
  echo "NanoMig: JTAG bridge patch applied ($nm)"
fi
echo "Build the core with: scripts/build_core.sh nano20k aga jtagmcu   (needs Gowin EDA, see README)"
