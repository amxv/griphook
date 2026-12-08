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

Every password, TOTP code, note or custom field needs the Secure Enclave to decrypt your master password, and that needs a fingerprint. By default the key accepts fingerprints only, with no typed-password fallback, and enrolling a new finger invalidates it. `griphook setup --allow-password` also accepts an Apple Watch or your Mac password.

One release goes like this:

1. Touch ID opens the sealed master password, for this request only.
2. Griphook takes a file lock, unlocks its own `bw` login with the password written to a pipe, syncs, and fetches exactly the requested items.
3. It runs `bw lock` straight away, including after an error or a signal, then writes the files.

The master password and session key live only in Griphook's memory for those few seconds. The session key reaches `bw` children through their environment, never their arguments.

## What's stored

Everything lives in `~/Library/Application Support/griphook/`, with directory mode `0700` and file mode `0600`.

| File | Contents |
| --- | --- |
| `bw/` | Griphook's own Bitwarden CLI login, encrypted by Bitwarden |
| `se-key` | The Secure Enclave key. It works only on this Mac and only after Touch ID |
| `master.sealed` | Your master password, sealed to that key and bound to your Bitwarden account ID |
| `index.json` | Item names, usernames, websites, folders and field labels. **No secret values** |
| `config.json` | `bw` path, server, Touch ID policy, auto-delete timeout |

Griphook writes no logs.

## Accepted risks

- **Metadata is visible to agents.** Any process running as you can read `index.json` or run `griphook search`: item names, usernames, websites and folders.
- **A fake sheet.** A process running as you can use the Secure Enclave key itself and show a Touch ID sheet with any text. Approve a Griphook sheet only when a Griphook window you're looking at asked for it. A real boundary needs agents running as a different macOS user.
- **The session key while fetching.** For the seconds of a fetch, a same-user process could read `BW_SESSION` from a `bw` child's environment. The key stops working at `bw lock`.
- **Delivered files** are readable by other processes running as you until they're deleted.
- **A misleading reason.** The window shows the agent's reason as written. You judge it, like any request.

## Distribution

Releases are ad-hoc signed, not notarized. The install script checks the release's SHA-256 checksum and verifies the app signature. Files written by `curl` and `tar` don't get the quarantine attribute, so Gatekeeper doesn't block the app. Griphook never disables Gatekeeper or strips quarantine attributes.
