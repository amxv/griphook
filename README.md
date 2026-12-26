# Griphook

Griphook lets AI agents use credentials from your Bitwarden vault on macOS, and save new or changed passwords to it. The agent picks the vault item and says why it needs it. You approve with one Touch ID. The agent gets a private folder of files that deletes itself after 60 seconds. Values never pass through the terminal or the chat.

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

Agents can also save a new login, change a login's password, username or autofill websites, or move an item to the trash, with Bitwarden generating passwords (`bw generate` options):

```bash
pw=$(griphook update -m "Rotating the GitHub password after the leak alert." \
  --item GitHub --with-old --generate -ulns --length 24)
# "$pw/old_password" and "$pw/password" fill the website's change-password form
```

A small window shows the agent's reason and exactly what it will read or change, and the Touch ID sheet appears beside it. See [For agents](https://griphook.ashray.xyz/docs/agents) and [Security](https://griphook.ashray.xyz/docs/security).

## Development

```bash
make test            # swift test
make build           # dist/Griphook.app (ad-hoc signed; set GRIPHOOK_SIGNING_KEY for a release-signed build that can use the Keychain)
make install-local   # link ~/.local/bin/griphook to the build
make check           # tests, app build, docs check, git diff --check
```

## License

Apache-2.0
