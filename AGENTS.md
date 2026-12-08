# AGENTS.md

Griphook lets agents ask a human for credentials from the human's Bitwarden vault on macOS. Swift only, Apple silicon only, one executable, no daemon.

## Product contract

- `griphook search [QUERY]` prints JSON metadata from the local index: id, name, type, username, hosts, folder, fields. Never secret values. No prompt.
- `griphook ask -m REASON --item ITEM NAME[=FIELD]...` opens a window and asks for Touch ID at once. On success stdout holds only the path of a private directory (`0700`) with one file per name (`0600`), exact value, no trailing newline. stderr never shows values.
- Exit codes: 0 delivered, 1 error, 2 usage error or cancelled.
- Usernames and website hosts need no Touch ID. Everything else needs exactly one Touch ID per request.
- Delivered directories auto-delete after the timeout (default 60s). `griphook timeout` is the only agent-visible setting.
- Human-only commands: `setup`, `status`, `sync`, `reset`.
- Griphook never writes to the vault, writes no logs, and never passes `BW_SESSION` or the master password in arguments.

## Layout

- `Sources/GriphookCore/`: testable logic. Paths and config, delivery and auto-delete, `bw` runner, index and search, field guessing, TOTP, HPKE seal and Secure Enclave key, vault lock, release flow, argument parsing.
- `Sources/griphook/`: CLI dispatch, help text (the agent contract), `ask`, human commands, AppKit windows in `Window/`.
- `Tests/GriphookCoreTests/`: unit tests, a fake `bw` for the release flow, and CLI tests against the built binary.
- `apps/`: `build.sh` (SwiftPM product wrapped into an ad-hoc signed `Griphook.app`), `Info.plist`, icon.
- `scripts/install.sh`: curl installer, served unchanged at https://griphook.ashray.xyz/install.sh.
- `docs/`: ZueDocs site. `.github/workflows/docs.yml` deploys it to Vercel with a project-scoped token (`VERCEL_TOKEN` secret, `VERCEL_ORG_ID` and `VERCEL_PROJECT_ID` variables). Git-triggered Vercel deploys are off.

## Development

- Test against the dev Bitwarden account, never a real vault. Point `GRIPHOOK_HOME` and `GRIPHOOK_TEMP_ROOT` at a scratch directory.
- Run `make check` before pushing. Keep every file under 1,000 lines.
- The Touch ID sheet reads "Griphook is trying to <reason>." Keep `touchIDReason` a short verb phrase.
- Releases: push a `v*` tag (`make release-tag VERSION=x.y.z`). The workflow tests, builds the Apple silicon app, smoke-tests the installer and publishes `griphook-darwin-arm64.tar.gz` with its `.sha256`.
- Distribution is ad-hoc signed and installed with curl and tar. Never disable Gatekeeper or strip quarantine attributes.
