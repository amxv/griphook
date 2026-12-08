#!/usr/bin/env bash
# Rebuilds the committed griphook-keychain helper. Run this ONLY to change the helper
# on purpose: its new hash makes every existing install run `griphook setup` again.
# Needs GRIPHOOK_SIGNING_KEY (the release key, PEM) and rcodesign.
set -euo pipefail
dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
apps="$(cd "${dir}/.." && pwd)"
: "${GRIPHOOK_SIGNING_KEY:?set GRIPHOOK_SIGNING_KEY to the release key PEM}"
rcodesign="${RCODESIGN:-rcodesign}"
swiftc -O -target arm64-apple-macos14.0 "${dir}/main.swift" -o "${dir}/griphook-keychain"
"${rcodesign}" sign --pem-file "${GRIPHOOK_SIGNING_KEY}" --pem-file "${apps}/signing/griphook-release.pem" \
  --binary-identifier xyz.ashray.griphook.keychain --code-signature-flags runtime "${dir}/griphook-keychain" >/dev/null
codesign -dvvv "${dir}/griphook-keychain" 2>&1 | sed -n "s/^CDHash=//p" | head -1 > "${dir}/griphook-keychain.cdhash"
echo "Built ${dir}/griphook-keychain (cdhash $(cat "${dir}/griphook-keychain.cdhash"))"
