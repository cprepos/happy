# Upstream origin

This directory was copied on 2026-11-29 from:

- Repository: https://github.com/slopus/happy-agent
- Tag: v0.4.113
- Commit: 8fe396461e1fcbfc86eb7fe48b8d5e0000cc0f6b

It is the same version every host already ran as a downloaded release, so the
copy does not change behaviour. This repository has fully diverged from
upstream: the copy is ours from now on, built from here
(`make -C selfhost agent-build`), and is not kept in sync with slopus/happy-agent.

Changes made at import:

- `.github/` moved to the repository's trash folder (no Actions workflows here).
- The husky `prepare` script removed from `package.json`.
- Every `AGENTS.md` / `CLAUDE.md` renamed to `UPSTREAM-AGENTS.md` /
  `UPSTREAM-CLAUDE.md`, so they are not picked up as instructions for this
  repository.
