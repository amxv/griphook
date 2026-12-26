#!/usr/bin/env bash
# Installs Griphook.app into ~/Applications and links the griphook command into ~/.local/bin.
# Run it again to update.
#   curl -fsSL https://griphook.ashray.xyz/install.sh | bash
# Releases are signed with Griphook's own certificate, so macOS sees every update as the same app and
# its Keychain access carries over. This is not notarization; curl and tar add no quarantine mark.
# Options (environment variables): GRIPHOOK_VERSION=x.y.z, and GRIPHOOK_INSTALL_DIR for the folder of
# the griphook link.
set -euo pipefail

repo="amxv/griphook"
app_id="xyz.ashray.griphook"
release_cert="2f1580a046573b28fc54cf72ea10918bed4267c6"
version="${GRIPHOOK_VERSION:-latest}"
link_dir="${GRIPHOOK_INSTALL_DIR:-${HOME}/.local/bin}"
link="${link_dir}/griphook"
apps_dir="${HOME}/Applications"
destination="${apps_dir}/Griphook.app"
inner="Contents/MacOS/griphook"
# Releases before 0.3.2 kept the app next to the link.
legacy="${link_dir}/Griphook.app"
asset_name="griphook-darwin-arm64.tar.gz"

die() {
  printf '[griphook install] ERROR: %s\n' "$*" >&2
  exit 1
}

log() {
  printf '[griphook install] %s\n' "$*"
}

[[ "$(uname -s)" == "Darwin" ]] || die "Griphook supports macOS only"
# 1 on Apple silicon, also in a terminal that runs under Rosetta.
[[ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" == 1 ]] || die "Griphook supports Apple silicon Macs only"
major="$(sw_vers -productVersion | cut -d. -f1)"
[[ "${major}" -ge 14 ]] || die "Griphook needs macOS 14 or newer"
[[ "${link_dir}" == /* ]] || die "GRIPHOOK_INSTALL_DIR must be an absolute path"

# Never touch something else that has the same name.
is_griphook() {
  [[ -d "$1" ]] && [[ "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" == "${app_id}" ]]
}
[[ ! -L "${destination}" ]] || die "${destination} is a symlink. Remove it first."
[[ ! -e "${destination}" ]] || is_griphook "${destination}" || die "${destination} is another app"
[[ -L "${link}" || ! -e "${link}" ]] || die "${link} is not a link to Griphook. Remove it first."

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
swap=""
cleanup() {
  # An interruption must not lose the installed app.
  if [[ -n "${swap}" && -d "${swap}/previous.app" && ! -e "${destination}" ]]; then
    mv "${swap}/previous.app" "${destination}"
  fi
  rm -rf "${temporary}" ${swap:+"${swap}"}
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
archive="${temporary}/${asset_name}"

download() {
  curl --fail --location --silent --show-error --connect-timeout 10 --max-time 120 \
    --retry 3 --retry-delay 1 "$1" -o "$2"
}

log "downloading ${asset_url}"
download "${asset_url}" "${archive}" || die "download failed"
download "${checksum_url}" "${archive}.sha256" || die "checksum download failed"

expected="$(awk 'NR==1 {print $1}' "${archive}.sha256")"
actual="$(shasum -a 256 "${archive}" | awk '{print $1}')"
[[ -n "${expected}" && "${actual}" == "${expected}" ]] || die "SHA-256 verification failed"
log "verified SHA-256 ${actual}"

mkdir -p "${temporary}/payload"
tar -xzf "${archive}" -C "${temporary}/payload"
app="${temporary}/payload/Griphook.app"
[[ -x "${app}/${inner}" ]] || die "release is missing Griphook.app"
# The checksum only shows that the download is complete. The certificate shows who built it.
verify() {
  codesign --verify --deep --strict "$1" &&
    codesign --verify --strict -R="identifier \"${app_id}\" and certificate leaf = H\"${release_cert}\"" "$1"
}
verify "${app}" || die "Griphook.app is not signed with Griphook's release certificate"
for installed in "${destination}" "${legacy}"; do
  is_griphook "${installed}" || continue
  # What macOS itself compares before it treats an update as the same app. Development builds have none.
  identity="$(codesign -d -r- "${installed}" 2>/dev/null | sed -n 's/^designated => //p')"
  [[ -z "${identity}" ]] || codesign --verify --strict -R="${identity}" "${app}" ||
    die "the new Griphook.app is signed differently from ${installed}; nothing was replaced"
  # An open request still needs the app's Keychain helper. Auto-delete ("__cleanup") does not.
  for pid in $(/usr/sbin/lsof -t "${installed}/${inner}" 2>/dev/null || true); do
    [[ "$(ps -ww -o command= -p "${pid}" 2>/dev/null)" == *" __cleanup "* ]] ||
      die "Griphook has an open window or request. Finish or cancel it, then run this again; nothing was replaced"
  done
done

mkdir -p "${apps_dir}" "${link_dir}"
swap="$(mktemp -d "${apps_dir}/.griphook-install.XXXXXX")"
cp -R "${app}" "${swap}/Griphook.app"
if [[ -d "${destination}" ]]; then mv "${destination}" "${swap}/previous.app"; fi
if ! mv "${swap}/Griphook.app" "${destination}" || ! verify "${destination}"; then
  rm -rf "${destination}" # cleanup puts the previous version back
  die "install failed; the previous version was put back"
fi
log "installed ${destination}"
ln -sfn "${destination}/${inner}" "${link}"
log "linked ${link}"
if [[ "${link_dir}" != "${apps_dir}" ]]; then
  if [[ -L "${legacy}" ]]; then
    rm "${legacy}"
  elif is_griphook "${legacy}"; then
    rm -rf "${legacy}"
    log "removed the old copy at ${legacy}"
  fi
fi

case ":${PATH}:" in
  *":${link_dir}:"*) ;;
  *) printf '\n%s is not on PATH. Add this to your shell profile:\n  export PATH="%s:$PATH"\n' "${link_dir}" "${link_dir}" ;;
esac

if [[ ! -e "${HOME}/Library/Application Support/griphook/config.json" ]]; then
  printf '\nNext, run this yourself in a terminal:\n  griphook setup\n'
fi
