---
title: For agents
description: The two commands agents use, their output, exit codes and field names.
summary: search, ask, and the rules for handling the files.
order: 2
category: Agents
---

# For agents

`griphook --help` is the contract agents follow. This page says the same in more detail. Add a line like this to your `AGENTS.md` or `CLAUDE.md`:

```text
When you need a credential from my Bitwarden vault, use griphook (see griphook --help).
```

## 1. Find the item

```bash
griphook search github
```

```json
[
  {
    "fields" : ["password", "username", "totp", "website"],
    "hosts" : ["github.com"],
    "id" : "8b539280-3c42-4f2a-bb2c-b51a000dbb29",
    "name" : "GitHub",
    "type" : "login",
    "username" : "you@example.com"
  }
]
```

Search matches every word against item names, usernames, websites and folders. It returns metadata only, with no prompt. `fields` lists what `ask` can release from the item. Custom fields appear as `field:LABEL`.

Usernames and websites are already in the search output, so an agent that needs only those doesn't have to ask.

## 2. Ask for it

```bash
creds=$(griphook ask -m "Logging in to GitHub to rotate the deploy key for northwind/infra." \
  --item 8b539280-3c42-4f2a-bb2c-b51a000dbb29 GITHUB_USERNAME GITHUB_PASSWORD)
```

- `-m REASON` is required: one or two sentences on why, shown to the human as written.
- `--item ITEM` takes an ID from search, or an exact item name when only one item has it. Several `--item` groups can share one request and one Touch ID.
- Each `NAME[=FIELD]` after an item becomes a file. `FIELD` is `password`, `username`, `totp`, `notes`, `website` or `field:LABEL`. Without it, Griphook guesses from the name:

| Name contains | Field |
| --- | --- |
| `USER`, `USERNAME`, `EMAIL`, `LOGIN` | username |
| `TOTP`, `OTP`, `2FA`, `MFA` | totp |
| a custom field label, such as `API_KEY` for "API Key" | that field |
| anything else | password |

## Output

- **stdout** holds only the path of a private directory (mode `0700`). It contains one file per name (mode `0600`) with exactly the value and no trailing newline.
- **stderr** says `Received GITHUB_PASSWORD (24 chars).` and never prints a value.
- The directory deletes itself after the timeout, 60 seconds by default. Reuse the files until then instead of asking again.

```bash
git credential approve <<EOF
protocol=https
host=github.com
username=$(cat "$creds/GITHUB_USERNAME")
password=$(cat "$creds/GITHUB_PASSWORD")
EOF
```

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | Delivered. |
| `1` | Error: Griphook isn't set up, Bitwarden failed, or the item is gone. Tell the human. |
| `2` | Usage error, or the human cancelled. Don't retry a cancel unless asked. |

## Rules

- Never print, log or paste a credential value. Read it from the file where it's used.
- TOTP codes last about 30 seconds. Use a TOTP file immediately.
- If an item is missing from search, ask the human to run `griphook sync`.
- `setup`, `status`, `sync` and `reset` are for the human. Agents don't run them.

## Timeout

```bash
griphook timeout        # Auto-delete timeout: 1m
griphook timeout 5m
```
