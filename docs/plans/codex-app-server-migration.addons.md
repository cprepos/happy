# Codex app-server migration: our additions

Our notes on `docs/plans/codex-app-server-migration.md`.

## Version check

`codex --version` must report >= 0.153.0, the app-server version our CLI is
maintained against. It is not tied to a default model: our CLI sends no model
unless one is picked, so Codex uses the account's own default (upstream's text
says the minimum exists because of its GPT-6.1 Sol default).
