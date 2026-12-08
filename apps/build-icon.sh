#!/usr/bin/env bash
# Regenerates Resources/AppIcon.icns from Resources/AppIcon.svg. Needs rsvg-convert.
set -euo pipefail
apps="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v rsvg-convert >/dev/null 2>&1 || { echo "rsvg-convert is required" >&2; exit 1; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/griphook-icon.XXXXXX")"
trap 'rm -rf "${tmp}"' EXIT
set_dir="${tmp}/AppIcon.iconset"
mkdir -p "${set_dir}"
for spec in 16:16x16 32:16x16@2x 32:32x32 64:32x32@2x 128:128x128 256:128x128@2x 256:256x256 512:256x256@2x 512:512x512 1024:512x512@2x; do
  rsvg-convert -w "${spec%%:*}" -h "${spec%%:*}" "${apps}/Resources/AppIcon.svg" > "${set_dir}/icon_${spec#*:}.png"
done
iconutil -c icns "${set_dir}" -o "${apps}/Resources/AppIcon.icns"
echo "Wrote ${apps}/Resources/AppIcon.icns"
