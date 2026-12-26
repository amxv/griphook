#!/usr/bin/env bash
# Builds Griphook.app: the SwiftPM product in a signed bundle. Without GRIPHOOK_SIGNING_KEY (a PEM file)
# the signature is ad-hoc and the build is for local development only.
# Apple silicon only.
# Usage: apps/build.sh [OUTPUT.app]
set -euo pipefail

apps="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${apps}/.." && pwd)"
output="${1:-${repo}/dist/Griphook.app}"
version="${GRIPHOOK_VERSION:-0.0.0}"
[[ "${version}" =~ ^[0-9]+(\.[0-9]+)*$ ]] || version="0.0.0"

cd "${repo}"
# Swift 6.4's package build records the oldest supported macOS as the SDK, which gives the app an old
# look (swift-package-manager issue 10696). Naming the SDK for the linker records the real one.
flags=(-c release --arch arm64 -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$(xcrun --sdk macosx --show-sdk-path)")
swift build "${flags[@]}"
product="$(swift build "${flags[@]}" --show-bin-path)/griphook"
sdk="$(vtool -show-build "${product}" | awk '$1 == "sdk" { print $2 }')"
[[ "${sdk}" == "$(xcrun --sdk macosx --show-sdk-version)" ]] || { echo "griphook records macOS SDK ${sdk}, not the one it was built with" >&2; exit 1; }

rm -rf "${output}"
mkdir -p "${output}/Contents/MacOS" "${output}/Contents/Resources"
cp "${apps}/Info.plist" "${output}/Contents/Info.plist"
cp "${apps}/Resources/AppIcon.icns" "${output}/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${version}" "${output}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${version}" "${output}/Contents/Info.plist"
cp "${product}" "${output}/Contents/MacOS/griphook"
# Debug records name the folders of the computer that built it.
strip -S -x "${output}/Contents/MacOS/griphook"
# The Keychain helper ships byte-for-byte as committed (see apps/keychain-helper).
mkdir -p "${output}/Contents/Helpers"
cp "${apps}/keychain-helper/griphook-keychain" "${output}/Contents/Helpers/griphook-keychain"

# Release builds are signed with Griphook's own certificate (apps/signing), so the
# Keychain trusts every update. Without the key, development builds are ad-hoc signed.
if [[ -n "${GRIPHOOK_SIGNING_KEY:-}" ]]; then
  # rcodesign signs with a key file, so no keychain or Apple account is involved.
  tool=0.29.0
  tool_sha256=d98372d5524226ccf9dc0eda03d4e4f5826182dabb2fc3f2bd303ed9113a748d
  tools="$HOME/Library/Caches/apple-codesign-$tool"
  rcodesign="$tools/apple-codesign-$tool-macos-universal/rcodesign"
  if [[ ! -x "$rcodesign" ]]; then
    download="$(mktemp -d)"
    trap 'rm -rf "$download"' EXIT
    curl --proto '=https' --tlsv1.2 -fsSL --retry 3 -o "$download/tool.tar.gz" \
      "https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign%2F$tool/apple-codesign-$tool-macos-universal.tar.gz"
    echo "$tool_sha256  $download/tool.tar.gz" | shasum -a 256 -c - >/dev/null
    mkdir -p "$tools"
    tar -xzf "$download/tool.tar.gz" -C "$tools"
  fi
  "${rcodesign}" sign \
    --pem-file "${GRIPHOOK_SIGNING_KEY}" \
    --pem-file "${apps}/signing/griphook-release.pem" \
    --code-signature-flags runtime \
    --exclude "Contents/Helpers/griphook-keychain" \
    "${output}" >/dev/null
  codesign -d -r- "${output}" 2>&1 | grep -q "certificate root = H\"$(cat "${apps}/signing/griphook-release.sha1")\"" || {
    echo "Griphook.app is not signed with the release certificate" >&2
    exit 1
  }
  signed="release certificate"
else
  codesign --force --sign - "${output}" >/dev/null
  signed="ad-hoc"
fi
codesign --verify --deep --strict "${output}"
helper_hash="$(codesign -dvvv "${output}/Contents/Helpers/griphook-keychain" 2>&1 | sed -n 's/^CDHash=//p' | head -1)"
[[ "${helper_hash}" == "$(cat "${apps}/keychain-helper/griphook-keychain.cdhash")" ]] || {
  echo "the Keychain helper's hash changed (${helper_hash}); existing installs would lose access" >&2
  exit 1
}
echo "Built ${output} (${version}, arm64, ${signed})"
