---
title: Quickstart
description: Install Griphook, connect it to Bitwarden, and approve your first request.
summary: From install to the first fingerprint in a few minutes.
order: 1
category: Start
---

# Quickstart

Griphook runs on Apple silicon Macs with macOS 14 or newer and Touch ID, and needs the official [Bitwarden CLI](https://bitwarden.com/help/cli/) (`bw`) 2026.11 or newer.

## Install

```bash
curl -fsSL https://griphook.ashray.xyz/install.sh | bash
```

The script downloads the release from GitHub, checks its SHA-256 checksum and Griphook's signing certificate, and installs:

```text
~/Applications/Griphook.app
~/.local/bin/griphook -> ~/Applications/Griphook.app/Contents/MacOS/griphook
```

Make sure `~/.local/bin` is on your `PATH`. Run the same command again to update. An install from before 0.3.2, which kept the app in `~/.local/bin`, is moved to `~/Applications` with its setup intact.

## Set up

Run this yourself, in a terminal:

```bash
griphook setup
```

1. Griphook finds `bw` and logs in with Bitwarden's own prompts: email, master password and two-step login. This login belongs to Griphook and is separate from any other `bw` login you use.
2. A Griphook window asks for your master password once more. Griphook checks it with Bitwarden, indexes item metadata, and seals the password to a key in your Mac's Secure Enclave. The sealed copy is kept in your login Keychain, where only Griphook can read it.
3. Touch ID once to finish. The sheet reads "Griphook is trying to finish setup."

> [!IMPORTANT]
> Griphook asks for your master password only during a `griphook setup` that you started. Never type it into a Griphook window you didn't expect.

For a self-hosted or EU server, run `griphook setup --server https://vault.example.com`.

## Your first request

Ask an agent to use Griphook, for example: "Log in to GitHub with my credentials from Griphook." The agent runs `griphook search github`, picks the item, and asks:

```bash
creds=$(griphook ask -m "Logging in to GitHub to rotate the deploy key." \
  --item GitHub GITHUB_USERNAME GITHUB_PASSWORD)
```

A small Griphook window opens with the agent's reason and the vault item and fields it asked for. The Touch ID sheet appears beside it:

> Griphook is trying to give an agent GitHub (you@example.com) username and password.

Touch the sensor and the agent gets a folder path. Cancel, and it gets nothing.

## Other commands

```bash
griphook status    # setup state, account, index age, auto-delete timeout
griphook log       # recent releases: items, fields, reason, which program asked
griphook sync      # Touch ID, then refresh the item index from Bitwarden
griphook reset     # delete the key, sealed password and index; log Griphook's bw out
```

Run `griphook sync` after adding items to the vault so agents can find them. Griphook also refreshes the index during any release when it's more than an hour old.
