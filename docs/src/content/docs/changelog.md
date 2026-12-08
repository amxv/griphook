---
title: Changelog
description: Release notes for Griphook.
order: 4
category: Start
---

# Changelog

## 0.1.0 (2026-12-08)

First release.

- `griphook search` lists vault item metadata for agents, with no prompt.
- `griphook ask` releases the chosen item fields after one Touch ID, as private files that delete themselves after 60 seconds.
- `griphook setup`, `status`, `sync` and `reset` for the human.
- The master password is sealed to a Secure Enclave key, and TOTP codes are computed locally.
