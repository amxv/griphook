---
title: Security
description: What Griphook stores, what protects each release, and what it can't stop.
summary: The threat model, stated plainly.
order: 3
category: Security
---

# Security

Griphook assumes agents run as your macOS user. They can read your files, read other processes' environments, start programs and drive the UI through Accessibility.

## What protects a release

Every password, TOTP code, note or custom field, and every change to the vault, needs two things:

1. **Your fingerprint.** Your master password is sealed to a key in your Mac's Secure Enclave. Opening it needs Touch ID. By default the key accepts fingerprints only, with no typed-password fallback, and enrolling a new finger invalidates it. `griphook setup --allow-password` also accepts an Apple Watch or your Mac password.
2. **Griphook itself.** The sealed password and the key reference live in your login Keychain, not in files. Only Griphook's signed Keychain helper can read that item, and the helper serves only a program signed with Griphook's release certificate. Any other program that tries the item gets a macOS prompt naming that program and asking for your Mac login password.

One release goes like this:

1. Griphook reads the sealed password from the Keychain, and Touch ID opens it for this request only.
2. Griphook takes a file lock, unlocks its own `bw` login with the password written to a pipe, syncs, and fetches exactly the requested items.
3. It runs `bw lock` straight away, including after an error or a signal, then writes the files and adds a line to the release log.

A change from `griphook create`, `update` or `delete` goes the same way. The window names the action and the item, Touch ID approves exactly that change, and Griphook hands `bw` the item on stdin, never in arguments. An update touches only the fields the window lists (password, username, autofill websites), and Bitwarden keeps the replaced password in the item's password history, so a bad change can be undone in Bitwarden. `griphook delete` only moves an item to Bitwarden's trash, where it stays restorable for 30 days.

The master password and session key live only in Griphook's memory for those few seconds. The session key reaches `bw` children through their environment, never their arguments.

## What's stored

| Where | Contents | Protection |
| --- | --- | --- |
| Login Keychain item "Griphook" | Your master password, sealed to the Secure Enclave key and bound to your Bitwarden account ID, plus the key reference | Needs Griphook's signed helper, then your fingerprint |
| `bw/` | Griphook's own Bitwarden CLI login | Encrypted by Bitwarden |
| `index.json` | Item names, usernames, websites, folders and field labels. **No secret values** | Readable by programs running as you, which is how agents search |
| `releases.log` | Each release or change: time, items, fields, the agent's reason and which program asked. **No values** | Mode `0600` |
| `config.json` | `bw` path, server, account, Touch ID policy, auto-delete timeout | Not sensitive |

Files live in `~/Library/Application Support/griphook/` (directory mode `0700`, files `0600`). Run `griphook log` to see recent releases and `griphook reset` to remove everything.

## Signing without an Apple Developer ID

Griphook is signed with its own certificate instead of an Apple Developer ID. The install script checks the release's SHA-256 checksum and refuses any app not signed with that certificate.

macOS ties a Keychain item to the exact build of an app that has no Apple Team ID. So a small helper, `Griphook.app/Contents/Helpers/griphook-keychain`, is the only program that touches the item. It is built once and shipped unchanged in every release, so updates keep access without asking you again. Its source is in the repository next to the committed binary, and the build fails if its hash ever changes.

Files written by `curl` and `tar` don't get the quarantine attribute, so Gatekeeper doesn't block the app. Griphook never disables Gatekeeper or strips quarantine attributes.

## Accepted risks

- **Metadata is visible to agents.** Any process running as you can read `index.json` or run `griphook search`: item names, usernames, websites and folders.
- **Prompts you didn't expect.** Approve a Griphook Touch ID sheet only when a Griphook window you're looking at asked for it. Never type your Mac password into a Keychain prompt about the "Griphook" item unless you know why it appeared.
- **The session key while fetching.** For the seconds of a fetch, a same-user process could read `BW_SESSION` from a `bw` child's environment. The key stops working at `bw lock`.
- **Delivered files** are readable by other processes running as you until they're deleted, 60 seconds by default.
- **A misleading reason.** The window shows the agent's reason as written. You judge it, like any request.
- **An unwanted change.** An approved `update` replaces a password; the old one stays in the item's password history in Bitwarden. An approved `delete` moves an item to the trash; restore it there within 30 days.
