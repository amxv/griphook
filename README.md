# Griphook

Griphook lets AI agents use credentials from your Bitwarden vault on macOS. The agent picks the vault item and says why it needs it. You approve with one Touch ID. The agent gets a private folder of files that deletes itself after 60 seconds. Values never pass through the terminal or the chat.

Docs: https://griphook.ashray.xyz

## Install

```bash
curl -fsSL https://griphook.ashray.xyz/install.sh | bash
griphook setup
```

Needs an Apple silicon Mac with macOS 14 or newer and Touch ID, and the [Bitwarden CLI](https://bitwarden.com/help/cli/) 2026.11 or newer.

## How agents use it

```bash
griphook search github          # item IDs, names, usernames, websites; no secrets, no prompt
creds=$(griphook ask -m "Logging in to the GitHub CLI to open the release PR." \
  --item GitHub GH_TOKEN=field:token)
gh auth login --with-token < "$creds/GH_TOKEN"
```

A small window shows the agent's reason and the exact items and fields, and the Touch ID sheet appears beside it. See [For agents](https://griphook.ashray.xyz/docs/agents) and [Security](https://griphook.ashray.xyz/docs/security).

## Development

```bash
make test            # swift test
make build           # dist/Griphook.app (ad-hoc signed; set GRIPHOOK_SIGNING_KEY for a release-signed build that can use the Keychain)
make install-local   # symlink the build into ~/.local/bin
make check           # tests, app build, docs check, git diff --check
```

## License

Apache-2.0
