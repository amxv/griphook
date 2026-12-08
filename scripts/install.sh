#!/usr/bin/env bash
# Installs Griphook.app and the griphook command into ~/.local/bin.
#   curl -fsSL https://griphook.ashray.xyz/install.sh | bash
set -euo pipefail

repo="amxv/griphook"
version="${GRIPHOOK_VERSION:-latest}"
install_dir="${GRIPHOOK_INSTALL_DIR:-${HOME}/.local/bin}"
asset_name="griphook-darwin-arm64.tar.gz"

die() {
  printf '[griphook install] ERROR: %s\n' "$*" >&2
  exit 1
}

log() {
  printf '[griphook install] %s\n' "$*"
}

[[ "$(uname -s)" == "Darwin" ]] || die "Griphook supports macOS only"
[[ "$(uname -m)" == "arm64" ]] || die "Griphook supports Apple silicon Macs only"
major="$(sw_vers -productVersion | cut -d. -f1)"
[[ "${major}" -ge 14 ]] || die "Griphook needs macOS 14 or newer"
command -v curl >/dev/null 2>&1 || die "curl is required"
command -v codesign >/dev/null 2>&1 || die "codesign is required"

if command -v shasum >/dev/null 2>&1; then
  checksum_file() { shasum -a 256 "$1" | awk '{print $1}'; }
elif command -v sha256sum >/dev/null 2>&1; then
  checksum_file() { sha256sum "$1" | awk '{print $1}'; }
else
  die "shasum or sha256sum is required"
fi

if [[ -n "${GRIPHOOK_ASSET_URL:-}" ]]; then
  asset_url="${GRIPHOOK_ASSET_URL}"
elif [[ "${version}" == "latest" ]]; then
  asset_url="https://github.com/${repo}/releases/latest/download/${asset_name}"
else
  [[ "${version}" == v* ]] || version="v${version}"
  asset_url="https://github.com/${repo}/releases/download/${version}/${asset_name}"
fi
checksum_url="${GRIPHOOK_CHECKSUM_URL:-${asset_url}.sha256}"

temporary="$(mktemp -d "${TMPDIR:-/tmp}/griphook-install.XXXXXX")"
trap 'rm -rf "${temporary}"' EXIT
archive="${temporary}/${asset_name}"

download() {
  curl --fail --location --silent --show-error --connect-timeout 10 --max-time 120 \
    --retry 3 --retry-delay 1 "$1" -o "$2"
}

log "downloading ${asset_url}"
download "${asset_url}" "${archive}" || die "download failed"
download "${checksum_url}" "${archive}.sha256" || die "checksum download failed"

expected="$(awk 'NR==1 {print $1}' "${archive}.sha256")"
actual="$(checksum_file "${archive}")"
[[ -n "${expected}" && "${actual}" == "${expected}" ]] || die "SHA-256 verification failed"
log "verified SHA-256 ${actual}"

mkdir -p "${temporary}/payload"
tar -xzf "${archive}" -C "${temporary}/payload"
app="${temporary}/payload/Griphook.app"
[[ -x "${app}/Contents/MacOS/griphook" ]] || die "release is missing Griphook.app"
codesign --verify --deep --strict "${app}" || die "Griphook.app signature verification failed"
# Releases are signed with Griphook's own certificate; refuse anything else.
release_cert="2f1580a046573b28fc54cf72ea10918bed4267c6"
codesign -d -r- "${app}" 2>&1 | grep -q "certificate root = H\"${release_cert}\"" \
  || die "Griphook.app is not signed with Griphook's release certificate"

mkdir -p "${install_dir}"
destination="${install_dir}/Griphook.app"
staged="${install_dir}/.Griphook.app.install.$$"
rm -rf "${staged}"
cp -R "${app}" "${staged}"
rm -rf "${destination}"
mv "${staged}" "${destination}"
ln -sfn "${destination}/Contents/MacOS/griphook" "${install_dir}/griphook"
log "installed ${destination}"
log "installed ${install_dir}/griphook -> Griphook.app/Contents/MacOS/griphook"

case ":${PATH}:" in
  *":${install_dir}:"*) ;;
  *) printf '\n%s is not on PATH. Add this to your shell profile:\n  export PATH="%s:$PATH"\n' "${install_dir}" "${install_dir}" ;;
esac

printf '\nNext, run this yourself in a terminal:\n  griphook setup\n'
