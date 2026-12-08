#!/usr/bin/env bash
# Builds Griphook.app: the SwiftPM product wrapped in an ad-hoc signed bundle.
# Apple silicon only.
# Usage: apps/build.sh [OUTPUT.app]
set -euo pipefail

apps="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${apps}/.." && pwd)"
output="${1:-${repo}/dist/Griphook.app}"
version="${GRIPHOOK_VERSION:-0.0.0}"
[[ "${version}" =~ ^[0-9]+(\.[0-9]+)*$ ]] || version="0.0.0"

cd "${repo}"
swift build -c release --arch arm64
product="$(swift build -c release --arch arm64 --show-bin-path)/griphook"

rm -rf "${output}"
mkdir -p "${output}/Contents/MacOS" "${output}/Contents/Resources"
cp "${apps}/Info.plist" "${output}/Contents/Info.plist"
cp "${apps}/Resources/AppIcon.icns" "${output}/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${version}" "${output}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${version}" "${output}/Contents/Info.plist"
cp "${product}" "${output}/Contents/MacOS/griphook"

codesign --force --sign - "${output}" >/dev/null
codesign --verify --deep --strict "${output}"
echo "Built ${output} (${version}, arm64)"
