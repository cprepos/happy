# Agent Workflow: fork rules

These rules are for this fork (`cprepos/happy`). They add to `AGENTS.md`,
which is kept as upstream's text so upstream merges apply cleanly. Where this
file and `AGENTS.md` differ, this file wins.

## Releasing anything (additions to `AGENTS.md`'s section)

The native iOS app (`packages/happy-ios`, bundle `org.girthbass.native`) is
not an EAS app. Installing it on the user's iPhone or iPad, directly or over the
air, goes through `.agents/skills/happy-ios-ota/SKILL.md`.

In this fork `origin` is the upstream we merge from (see the next section), so
the `main` a release must match is **`fork/main`**: read `origin/main` as
`fork/main` wherever the release skill says it. The Expo preflight script that
used to enforce this went with the Expo app; nothing checks it for you now.

Notes for `.agents/skills/release/SKILL.md`, which is kept as upstream's text:

- Read `origin/main` as `fork/main` in its Step 0, and push to `fork`, never
  `origin`. Where Step 0 says to push first (`AGENTS.md` "Sync To Main"), use
  the "Sync To Main" section of this file.
- Its `gh workflow run ... --repo slopus/happy`, TeamCity and store steps are
  upstream's; ask the user before using any of them from here.
- Installing the native iOS app on the user's devices is
  `.agents/skills/happy-ios-ota/SKILL.md`, not the release skill.

## iOS Device Builds Go Through `make`

Any iOS build that will be signed or installed on a phone or iPad goes only
through `make -C packages/happy-ios ios-build-device` (or `ios-build-ipad-mac`),
which applies the device patch: our team, Preview bundle id
`org.girthbass.native`, empty entitlements. Never hand-roll one: no ad-hoc
scripts, no rsync of unpatched source into `~/happy-fast/trees/device-*`, no
running `bin/mac/build-device.sh` directly.

Why: a build with upstream's `com.slopus.happy.preview`, signed with our app
id, installs as a second app sharing our keychain group; opening it runs the
fresh-install wipe and deletes the computer pairings. `sign.sh` refuses such
builds (exit 92) and `build-device.sh` fails Preview with exit 4 -- those are a
backstop, not permission to build around `make`.

## Pushes Go To `fork`, Never `origin`

This repo has two push remotes:

- `fork` -> `git@github.com:cprepos/happy.git` -- **ours. Every push goes here.**
- `origin` -> `https://github.com/slopus/happy` -- the shared upstream we forked.
  **Never push to it**, on any branch or tag. Tags go to `fork` as well, for
  example the Tauri release tag in `docs/plans/tauri-desktop-packaging.md`:
  `git push fork --tags`.

`origin/main` advances on its own (in one recent window, 36 of 37 new commits
were a single upstream maintainer's), while our work sits on long-lived branches
that run hundreds of commits ahead of it. A push to `origin` therefore does not
"sync" anything -- it dumps unrelated app and CLI work onto a repo that is not
ours. Fetching `origin` is fine and often necessary; pushing is not.

`main` is our working line, and it is what the deploy checkout at
`/home/prep/happy` has checked out -- so `fork/main` is the target, and a push
there is one `git merge --ff-only` away from being deployable.

There is no `selfhost` branch any more. It and `main` had drifted into two
rebased copies of the same project -- 188 of one side's 223 commits had a
subject twin on the other -- which meant every change had to be landed twice
and each copy quietly missed things the other had (`selfhost` had no copy of
the ~190 happy-ios files behind the Mac app target; `main` had none of the
later voice work). They were merged on 2026-10-29 and `selfhost` was deleted.

One carve-out: inside GitHub Actions, `origin` is whatever repo the workflow is
running in, so `git push origin HEAD:main` in `.github/workflows/` is already
pushing to the fork. Leave it alone -- an Actions checkout has no `fork` remote,
so "correcting" it breaks CI. The rule above is about pushes from a developer or
agent working tree.

## Sync To Main (replaces `AGENTS.md`'s section)

This whole section replaces upstream's "Sync To Main" in `AGENTS.md`, whose
step 3 pushes to `origin`.

When the user says `sync to main` or `synt to main`, they mean:

1. Fetch the upstream (`git fetch origin main`) so you can see what has landed.
2. Rebase the current branch on `origin/main`.
3. Push the current HEAD to **`fork`** with a normal push:
   `git push fork HEAD:main`

Step 3 does **not** push to `origin`, which is the shared upstream -- see the
section above. Before pushing, show the commits the push contains, and confirm
the branch if it is anything other than `fork/main`.

Do not force push for this workflow.

## Keeping Our Changes In Addons

Before merging upstream or adding any change of ours to an upstream file,
read `.agents/skills/happy-upstream-management/SKILL.md`.

## Upstream Merges: Generated Translation Files

The translation outputs listed in `.gitattributes` use the `regenerated`
merge driver: on a merge they keep our side, and are generated again
afterwards (`make -C packages/happy-i18n merge-drivers` once per clone, then
`make -C packages/happy-i18n translations` after each merge).

After every upstream merge, rerun the translation-counts script
(`node packages/happy-ios/scripts/translation-counts.mjs`, which the
`translations` target also runs) and commit any change to
`packages/happy-ios/Tests/HappyCoreTests/Fixtures/translation-counts.json`
with the merge. It counts HappyUI's `Strings` sources as well as the
catalogs, so an upstream `Strings` file can change it even when no catalog
changed; a stale fixture fails `TranslationCatalogTests`.

## Upstream Merges: Removed UI Flows

When an upstream intake removes a screen, alert or flow, grep our tests
(`packages/happy-ios/Tests/`) for its user-facing strings and its types, and
mirror upstream's own test change in ours. Our tests are not in upstream's
diff, so nothing else flags them; they fail later as a test waiting for UI
that no longer comes up. Example: 781204ffc removed the "Picture not set"
alert (`paintBotFace`), and our hosted legacy-bot spawn test kept waiting for
it until it was changed to expect no alert, as upstream's test does.

When upstream adds a `Sources/**/NativeTranslations+*.swift` string file, add
its key prefix (for example `native.compute.`) to `otherPrefixes` in
`packages/happy-ios/Tests/HappyCoreTests/AccountKindNamingTests.swift`. That
allowlist is ours, upstream's test has none, and a prefix missing from it
fails `testEveryLanguageHasTheKindsWords`.

## Our Docs

Upstream docs keep at most one `<!-- addons -->` pointer line; our text lives
in these files (and the `*.addons.md` files next to upstream docs):

- `docs/deployment.addons.md`: our server's optional Redis and S3, standalone
  mode, extra env vars.
- `docs/plans/codex-app-server-migration.addons.md`: the Codex version check
  without a default model.
- `docs/plans/android-parity.md`: plan for bringing Android up to the iOS app.
- `docs/plans/happyify-desktop-sync.md`: desktop app sessions in the daemon.
- `browser-stack/README.md`, `browser-stack/browser/README.md`,
  `browser-stack/browser/docs/per-chat-pods-plan.md`,
  `browser-stack/browser/filler/README.md`: the live browser and the filler.
- `selfhost/README.md`, `selfhost/VOICE_SERVICES.md`,
  `selfhost/happy-agent/README.md`, `selfhost/mac-voice/README.md`,
  `selfhost/mac-voice/experiments/README.md`, `selfhost/vault/README.md`,
  `selfhost/vault/docs/plan.md`: the self-hosted stack.
- `packages/happy-server-rs/docs/addons.md`: the Rust server's addons.
- Skills: `.agents/skills/happy-upstream-management/SKILL.md`,
  `.agents/skills/happy-ios-ota/SKILL.md`, `.agents/skills/agent-vault/SKILL.md`.
