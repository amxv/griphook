#!/usr/bin/env bash
# Builds, signs and publishes a release:
#   scripts/release-mac.sh X.Y.Z
# GitHub Actions runs it when the tag vX.Y.Z is pushed. Run it on your own Mac
# when no Mac runner is available: it signs with the same key, from the login
# Keychain. It builds the pushed tag, never the working tree. The release
# appears together with its archive, and a published one is never replaced.
set -euo pipefail

repo=amxv/griphook
workflow=release-macos.yml
die() { echo "release-mac: $*" >&2; exit 1; }
say() { echo "release-mac: $*"; }

version="${1:-}"
version="${version#v}"
[[ $# -eq 1 && "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "expected one version like 1.2.3"
[[ "$(uname -s)" == Darwin ]] || die "this needs a Mac"
tag="v$version"
asset=griphook-darwin-arm64.tar.gz
cd "$(dirname "$0")/.."

published() { gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft 2>/dev/null | grep -q false; }
if published; then say "$tag is already published"; exit 0; fi

temporary="$(mktemp -d)"
work="$temporary/source"
cleanup() {
  git worktree remove --force "$work" >/dev/null 2>&1 || true
  rm -rf "$temporary"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

git fetch --quiet --force origin "refs/tags/$tag:refs/tags/$tag" || die "$tag is not pushed"
git worktree add --quiet --detach "$work" "$tag"
awk -v heading="## $version " 'index($0, heading) == 1 { on=1; next } /^## / { on=0 } on' "$work/docs/src/content/docs/changelog.md" >"$temporary/notes.md"
grep -q '[^[:space:]]' "$temporary/notes.md" || die "the changelog in $tag has no section for $version"

(cd "$work" && swift test)

# The key is a PEM file: a secret in GitHub Actions, a login Keychain item on a Mac. The Keychain
# prints a value with line breaks as hex.
key="$temporary/key.pem"
encoded="${SIGNING_KEY_PEM:-}"
if [[ -z "$encoded" ]]; then
  [[ -z "${GITHUB_ACTIONS:-}" ]] || die "the GRIPHOOK_SIGNING_KEY_PEM secret is missing"
  encoded="$(security find-generic-password -s "griphook release signing key" -w 2>/dev/null)" ||
    die "this Mac's Keychain has no \"griphook release signing key\""
  [[ "$encoded" == *-----* ]] || encoded="$(xxd -r -p <<<"$encoded")"
fi
(umask 077; printf '%s\n' "$encoded" >"$key")
unset encoded SIGNING_KEY_PEM
certificate="$work/apps/signing/griphook-release.pem"
[[ "$(/usr/bin/openssl pkey -in "$key" -pubout 2>/dev/null)" == "$(/usr/bin/openssl x509 -in "$certificate" -noout -pubkey)" ]] ||
  die "the signing key does not belong to the certificate in $tag"
leaf="$(/usr/bin/openssl x509 -in "$certificate" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr 'A-F' 'a-f')"
grep -Fxq "release_cert=\"$leaf\"" "$work/scripts/install.sh" || die "install.sh in $tag does not pin the release certificate"

stage="$temporary/stage"
out="$temporary/out"
mkdir "$out" "$stage"
GRIPHOOK_SIGNING_KEY="$key" GRIPHOOK_VERSION="$version" "$work/apps/build.sh" "$stage/Griphook.app"
rm -f "$key"
[[ "$(lipo -archs "$stage/Griphook.app/Contents/MacOS/griphook")" == arm64 ]] || die "the build is not arm64"
if LC_ALL=C grep -raFq -e "$HOME/" -e "$work/" "$stage/Griphook.app"; then
  die "the build contains a path from this computer"
fi
COPYFILE_DISABLE=1 tar --uid 0 --gid 0 -czf "$out/$asset" -C "$stage" Griphook.app
(cd "$out" && shasum -a 256 "$asset" >"$asset.sha256")

# Install the result the way a user would, in a throwaway home: first from scratch, then as an update.
mkdir "$temporary/home"
for _ in fresh update; do
  HOME="$temporary/home" GRIPHOOK_INSTALL_DIR='' GRIPHOOK_ASSET_URL="file://$out/$asset" bash "$work/scripts/install.sh"
done
[[ "$("$temporary/home/.local/bin/griphook" --version)" == "griphook $version" ]] || die "the installed command has another version"

if [[ -z "${GITHUB_ACTIONS:-}" ]]; then
  # A runner that turns up now must not publish a second build.
  for run in $(gh run list --repo "$repo" --workflow "$workflow" --branch "$tag" --json databaseId,status \
      --jq '.[] | select(.status != "completed") | .databaseId'); do
    say "cancelling the waiting GitHub Actions run $run"
    gh run cancel "$run" --repo "$repo" >/dev/null || true
    for _ in {1..60}; do
      [[ "$(gh run view "$run" --repo "$repo" --json status --jq .status)" != completed ]] || continue 2
      sleep 2
    done
    die "GitHub Actions run $run did not stop; nothing was published"
  done
fi
if published; then say "$tag was published in the meantime; nothing was replaced"; exit 0; fi
# gh uploads the files to a draft and publishes it last, so the latest release always has its archive.
gh release create "$tag" --repo "$repo" --verify-tag --title "Griphook $version" \
  --notes-file "$temporary/notes.md" "$out/$asset" "$out/$asset.sha256"
# GitHub can answer "not found" for a while after an upload. Finish when users can download it.
url="https://github.com/$repo/releases/download/$tag/$asset"
for _ in {1..40}; do
  if curl --proto '=https' -fsSL -o "$temporary/served" "$url" 2>/dev/null &&
    curl --proto '=https' -fsSL "$url.sha256" 2>/dev/null | cmp -s - "$out/$asset.sha256" &&
    cmp -s "$temporary/served" "$out/$asset"; then
    say "published $tag"
    exit 0
  fi
  sleep 5
done
die "$tag is published, but GitHub does not serve its archive yet; check $url"
