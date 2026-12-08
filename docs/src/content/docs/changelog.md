---
title: Changelog
description: Release notes for Griphook.
order: 4
category: Start
---

# Changelog

## 0.2.0 (2026-12-08)

- The sealed master password now lives in your login Keychain instead of a file. Only Griphook's signed Keychain helper can read it, and updates keep access without asking again.
- Releases are signed with Griphook's own certificate, with hardened runtime. The install script refuses apps signed with anything else.
- `griphook log` lists recent releases: time, items, fields, the agent's reason and which program asked. Never values.

Upgrading from 0.1.0: run the install script, then `griphook setup` again.

## 0.1.0 (2026-12-08)

First release.

- `griphook search` lists vault item metadata for agents, with no prompt.
- `griphook ask` releases the chosen item fields after one Touch ID, as private files that delete themselves after 60 seconds.
- `griphook setup`, `status`, `sync` and `reset` for the human.
- The master password is sealed to a Secure Enclave key, and TOTP codes are computed locally.
