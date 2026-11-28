# Session owner lock (removed 2026-11-28)

What it was: a per-session owner lock in packages/happy-cli. Each CLI process
serving a Happy session took `~/.happy/sessions/<session id>.lock` (pid plus
process start time). A second process for the same session exited before
opening a socket, `happy resume` refused to start one, and the daemon adopted
the lock's live owner instead of spawning another. A transcript gate in the
session client also stopped forwarding once the lock named another process,
and skipped transcript uuids already forwarded by this process.

Commits that added it: f136b405f, 3564f353c, a1f7ee83d, cb3fe3bbc.

Files here (path under packages/happy-cli/src, `/` written as `_`):
- addons/sessionOwner.ts (+ test): the hooks the upstream files called
- daemon/sessionOwnerLock.ts (+ test): the lock itself
- utils/processStartTime.ts (+ test): process identity for the lock (no other users)
- api/api.sessionOwner.test.ts

Why removed: the user decided on 2026-11-28 "Keep mirror, drop lock, skip
duplicate IDs". The CLI goes back to upstream's behaviour (upstream's own
guard is daemon/sessionLiveness.ts, hasPersistedProcessConflict).

The one case the lock still mattered for was the desktop app mirror
(`happy attach`): two attach processes for one desktop chat both forwarded
every transcript entry, so the phone showed every reply twice. That is now
handled by skipping duplicate message ids (src/addons/desktop/mirrorDedupe.ts).

The existing `~/.happy/sessions/*.lock` files were left on disk; nothing reads
them any more.
