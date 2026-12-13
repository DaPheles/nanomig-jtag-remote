#!/usr/bin/env bash
# Unpack a Gowin EDA Linux tarball (downloaded manually from gowinsemi.com, free account needed)
# into ~/gowin/<name> and point it at Sipeed's public floating license server (same as NanoMig CI).
#   ./install_gowin.sh ~/Downloads/Gowin_V1.9.12.04_linux.tar.gz
# Re-running is safe: an already extracted tree is reused (FORCE=1 re-extracts).
set -eo pipefail

tarball="${1:-}"
[[ -n "$tarball" ]] || { echo "usage: $0 <Gowin_..._linux.tar.gz>" >&2; exit 1; }
name="$(basename "$tarball" .tar.gz)"
dest="$HOME/gowin/$name"

if [[ -x "$dest/IDE/bin/gw_sh" && "${FORCE:-0}" != 1 ]]; then
  echo "Already extracted: $dest (FORCE=1 to re-extract)"
else
  [[ -f "$tarball" ]] || { echo "not found: $tarball" >&2; exit 1; }
  mkdir -p "$dest"
  echo "Extracting to $dest ..."
  tar -xzf "$tarball" -C "$dest"
fi

gw_sh_path="$(find "$dest" -path '*/IDE/bin/gw_sh' -type f -print -quit 2>/dev/null || true)"
if [[ -z "$gw_sh_path" || ! -x "$gw_sh_path" ]]; then
  echo "IDE/bin/gw_sh not found below $dest" >&2; exit 1
fi
bin_dir="$(dirname "$gw_sh_path")"

# Education editions need no license; the standard edition uses Sipeed's license server.
printf '[license]\nlic="%s"\n' "${GOWIN_LICENSE_SERVER:-gowinlic.sipeed.com:10559}" > "$bin_dir/gwlicense.ini"
ln -sfn "$dest" "$HOME/gowin/current"
echo "Installed. gw_sh: $gw_sh_path"
echo "License: $(tr '\n' ' ' < "$bin_dir/gwlicense.ini")"
echo "~/gowin/current -> $dest"
