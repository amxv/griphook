# AGENTS.md

Griphook lets agents ask a human for credentials from the human's Bitwarden vault on macOS, and save new or changed passwords there. Swift only, Apple silicon only, one executable, no daemon.

## Product contract

- `griphook search [QUERY]` prints JSON metadata from the local index: id, name, type, username, hosts, folder, fields. Never secret values. No prompt.
- `griphook ask -m REASON --item ITEM NAME[=FIELD]...` opens a window and asks for Touch ID at once. On success stdout holds only the path of a private directory (`0700`) with one file per name (`0600`), exact value, no trailing newline. stderr never shows values.
- `griphook create -m REASON --name NAME [--username U] [--url URL]... PASSWORD` saves a new login; `griphook update -m REASON --item ITEM [PASSWORD] [--with-old] [--username U] [--url URL]... [--remove-url HOST]...` changes a login's password, username or autofill websites. PASSWORD is `--generate` plus `bw generate` options, or `--password-file FILE`. The window shows each change, one Touch ID applies it, and when a password was set stdout is a private directory holding `password` (and `old_password` with `--with-old`); otherwise stdout is empty. `griphook delete -m REASON --item ITEM` moves any item to Bitwarden's trash (never permanently), stdout empty. Bitwarden keeps the replaced password in the item's password history.
- Exit codes: 0 delivered, 1 error, 2 usage error or cancelled.
- Usernames and website hosts need no Touch ID. Everything else needs exactly one Touch ID per request.
- Delivered directories auto-delete after the timeout (default 60s). `griphook timeout` is the only agent-visible setting.
- Human-only commands: `setup`, `status`, `sync`, `reset`.
- Griphook writes to the vault only through an approved `create`, `update` or `delete` (trash only, never permanent), and changes nothing but the fields it shows. It never logs values, and never passes `BW_SESSION`, the master password or item JSON in arguments (item JSON goes to `bw` on stdin). `griphook log` (human) lists releases and changes without values.

## Layout

- `Sources/GriphookCore/`: testable logic. Paths and config, delivery and auto-delete, `bw` runner, index and search, field guessing, TOTP, password generator options, vault writes, HPKE seal and Secure Enclave key, vault lock, release flow, argument parsing.
- `Sources/griphook/`: CLI dispatch, help text (the agent contract), `ask`, human commands, AppKit windows in `Window/`.
- `Tests/GriphookCoreTests/`: unit tests, a fake `bw` for the release flow, and CLI tests against the built binary.
- `apps/`: `build.sh` (SwiftPM product wrapped into `Griphook.app`), `Info.plist`, icon.
- `apps/signing/`: the public release certificate and its SHA-1. The private key is the `GRIPHOOK_SIGNING_KEY_PEM` Actions secret (the maintainer keeps a backup in their login Keychain, "griphook release signing key"). With `GRIPHOOK_SIGNING_KEY` set, `build.sh` signs with `rcodesign` and hardened runtime; otherwise it signs ad-hoc, and ad-hoc builds cannot use the Keychain.
- `apps/keychain-helper/`: `griphook-keychain`, the only program that touches the Keychain item. macOS pins the item to the creator's exact cdhash when there is no Team ID, so this helper is committed as a signed binary and shipped unchanged; `build.sh` fails if its cdhash differs from `griphook-keychain.cdhash`. Never rebuild it casually: a new hash forces every user to run `griphook setup` again.
- `scripts/install.sh`: curl installer, served unchanged at https://griphook.ashray.xyz/install.sh. It also moves installs from before 0.3.2 out of `~/.local/bin`.
- `docs/`: ZueDocs site. `.github/workflows/docs.yml` deploys it to Vercel with a project-scoped token (`VERCEL_TOKEN` secret, `VERCEL_ORG_ID` and `VERCEL_PROJECT_ID` variables). Git-triggered Vercel deploys are off.

## Development

- Test against the dev Bitwarden account, never a real vault. Point `GRIPHOOK_HOME` and `GRIPHOOK_TEMP_ROOT` at a scratch directory.
- Run `make check` before pushing. Keep every file under 1,000 lines.
- The Touch ID sheet reads "Griphook is trying to <reason>." Keep `touchIDReason` a short verb phrase.
- Releases: add a section to `docs/src/content/docs/changelog.md` (it becomes the release notes), then push a `v*` tag (`make release-tag VERSION=x.y.z`). `.github/workflows/release-macos.yml` runs `scripts/release-mac.sh`, which tests, builds and signs the tagged Apple silicon app, tries the installer in a throwaway home and publishes `griphook-darwin-arm64.tar.gz` with its `.sha256`. If no Mac runner has started after about 10 minutes, run `make release-mac VERSION=x.y.z` on the maintainer's Mac: same script, same key, and it stops the waiting run.
- Distribution: self-signed (not notarized), installed with curl and tar into `~/Applications`, with `~/.local/bin/griphook` linking into the app; `install.sh` pins the release certificate. Never disable Gatekeeper or strip quarantine attributes.
