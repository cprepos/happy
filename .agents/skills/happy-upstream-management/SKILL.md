---
name: happy-upstream-management
description: >
  How to keep our changes to this repo out of upstream's way so upstream
  (slopus/happy, remote `origin`) keeps merging in painlessly. Use when
  merging or syncing upstream, resolving upstream conflicts, adding any new
  feature or change of ours to an upstream file, reviewing our diff from
  upstream, or deciding whether to keep a change of ours or take upstream's.
---

# Upstream management

`origin` is upstream (slopus/happy); `fork` (cprepos/happy) is ours. Read
`AGENTS.addons.md` first; it wins over `AGENTS.md`, which stays upstream's text.

## 1. The rule

The user, 2026-11-27: "The goal is to minimize changes from main and to start
to better integrate with the codebase so we can keep getting upstream changes."
And 2026-11-28: "literally [all] of our changes should be extensions".

- **All of our code lives in our own files**:
  - Swift: `<Type>+Addons.swift` extensions;
  - CLI: `packages/happy-cli/src/addons/`;
  - Rust server: `packages/happy-server-rs/src/addons/`;
  - docs: `*.addons.md` files (`AGENTS.addons.md`, `docs/addons.md`).
- **Upstream files get only one-line hooks**, each marked `// addons`.
- **The live browser is the one must-have feature.** Never trade any of its
  behaviour away to shrink the diff: the inline Chromium card, the floating
  player, take-control (VNC), the red line, the LAN to localhost fallback and
  link chips.
- **Everywhere else, prefer upstream.** If upstream fully covers a change of
  ours, drop ours without asking and name the drop in the report. If taking
  upstream loses a feature or changes behaviour, lay out the trade-off and get
  the user's specific yes for that item.
- Our code is called **addons**. Never "fork" (that is only the git remote)
  and never "plugins" (upstream owns Plugins: `HappyCore/Plugins/`, `/v0/plugins`).

## 2. Why conflicts happen

Git merges line by line. If we edited lines and upstream edited the same lines
(or lines next to them), that is a conflict. New files of ours never conflict.
A *hot file* is one upstream edits every week; one inline line of ours there
conflicts again and again.

Measure both sides before touching a file:

```sh
git fetch origin main
git log --oneline --since=90.days origin/main -- <file> | wc -l   # upstream churn
git diff --numstat origin/main HEAD -- <file>                      # our footprint vs upstream tip
git diff --stat origin/main...HEAD -- <file>                       # ours only, from the merge base
```

High churn plus a large footprint is where the next merge will hurt. In Nov
2026 the top hot spots were LegacyChatViewController, ChatViewController,
AccountSession, SyncEngine, Conversation, SessionComposerView,
ChatUltraKeyboard, AgentConnections, HomeScreens and AgentInputCard.

## 3. The pattern, per language

### Swift (packages/happy-ios)

An *extension* adds methods to an existing type from another file. That is
how our code leaves upstream's file.

**The addons file.** `Sources/HappyUI/Chat/LegacyChatViewController+Addons.swift`:

```swift
// Our additions to `LegacyChatViewController`, kept out of the upstream file
// so upstream merges don't conflict there; the upstream file only calls in,
// one line per call site marked `// addons`.
extension LegacyChatViewController {
    func liveBrowserWillAppear() { ... }
}
```

**The hook.** One call line in the upstream file. Put it at the end of a block,
not in the middle of upstream's logic:

```swift
override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    appeared = true
    liveBrowserWillAppear() // addons
```

**State: one associated object.** Extensions can't add *stored properties*
(fields holding a value). Keep all our state in one class of ours and attach
it to the upstream object with the Objective-C runtime, under a private
static key:

```swift
private static var liveBrowserKey: UInt8 = 0

var liveBrowser: LegacyChatLiveBrowser {
    if let kept = objc_getAssociatedObject(self, &Self.liveBrowserKey) as? LegacyChatLiveBrowser { return kept }
    let made = LegacyChatLiveBrowser(dock: LiveBrowserDock(host: self, chatKey: "session.\(chatId)"))
    objc_setAssociatedObject(self, &Self.liveBrowserKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return made
}
```

For one value, a computed property over the same calls works too
(`SessionComposerView+Addons.swift`, `liveBrowserText`).

**Widening access, only when needed.** A `private` member is invisible to
other files, including our extension file. If the hook can't pass the value in,
drop `private` (Swift's default, *internal*, means visible within the module)
and mark it:

```swift
let account: AccountSession // addons: read by +Addons
private(set) var appeared = false // addons: read by +Addons
func layout(width: CGFloat) -> AgentInputLayout { // addons: read by +Addons
```

When the item is small, copying the upstream helper into addons (with a source
comment) beats widening it.

**Overrides stay in the class body.** An *override* (`override func
viewWillAppear`) replaces a superclass method. A class can override a method
only once, and upstream's override is already in its class body (Swift mostly
forbids overrides in extensions anyway). Keep upstream's override and add a
one-line call into addons, as above.

**Enum cases and struct fields can't move.** An enum's cases and a struct's
stored fields must be declared in the type itself. Put each on its own line,
after upstream's last member, marked with where its code lives:

```swift
case liveBrowser(LiveBrowserLink) // addons: LiveBrowserChipView, which opens the chat's player
public var liveBrowser: LiveBrowserLink? // addons: ChatRows+Addons
public var liveNavigate: LiveBrowserNavigate? // addons
```

**New files need no wiring.** The SwiftPM targets in `Package.swift` compile
every file in their directory, so a new `+Addons.swift` file is picked up
automatically.

### TypeScript CLI (packages/happy-cli)

A module in `src/addons/`, called from upstream with one line:

```ts
import { registerDesktopRoutes } from '@/addons/desktopRoutes'; // addons
registerDesktopRoutes(app); // addons                       (daemon/controlServer.ts)

const response = reconnectedSession(sessionEnv.reconnect, metadata, state, log) // addons
  ?? await api.getOrCreateSession({ tag: sessionTag, metadata, state });
```

Subcommands go through one command hook in `src/index.ts`:

```ts
if (await runAddonCommand(args)) return // addons
```

Union members and list entries each go on their own line, after upstream's:

```ts
        | 'opencode' // addons
        | 'claude-desktop'; // addons
```

### Rust server (packages/happy-server-rs)

This is the model; the 414e761fc merge had zero conflicts here. Follow
`packages/happy-server-rs/docs/addons.md`:

- code in `src/addons/` (`webapp.rs`, `heartbeat.rs`);
- settings read from the environment on first use, and shared state in
  statics, so upstream's `Config` and `App` stay unchanged;
- every touch point listed, with a line budget, in the doc's `touch-points`
  block: `mod addons;` in main.rs, `crate::addons::register(r, c);` as the
  last line of `routes::register`, and three heartbeat calls;
- a private upstream item is copied, not made public, and tagged
  `// upstream-copy: <file> <item> <hash>` so drift is warned about.

### Docs

Our text goes in `*.addons.md` files. An upstream doc gets at most one pointer
line. Never edit `AGENTS.md`; additions and overrides go in `AGENTS.addons.md`.

### Configuration and stand-in servers

The best change is one that doesn't touch app code at all. The voice is the
example: upstream's ElevenLabs call code runs unchanged against our
ElevenLabs-compatible server (`packages/elevenlabs-server`). Build-time
`scripts/call-server-plist.sh` injects `HappyCallTokenURL`,
`HappyCallLiveKitURL`, `HappyCallAgentID` and `HappyCallMinutes` into a copy
of the Info.plist, and `CallServer+Addons.swift` hands them to the SDK. The
upstream footprint is two lines: `CallServer.start()` in AppDelegate and
`CallServer.allowance(...)` in CallController. That replaced our whole relay
voice.

## 4. Before adding any change

1. **Does upstream already have it?** `git fetch origin main` and look in
   `origin/main`, including recent commits. If so, use theirs.
2. **Can it be configuration?** Env vars, plist keys, a stand-in server.
3. **Can it be a new file?** An extension, an addons module, a new route
   registered from addons.
4. **What is the smallest hook?** One call line. Pass values in through the
   call rather than widening access.
5. **Is the hook somewhere upstream rarely edits?** The end of a function, the
   last enum member, the last line of a register function. Check the churn
   (section 2) of the spot you pick.

## 5. Merging upstream, step by step

1. `git fetch origin main`, then confirm the tip with
   `git ls-remote origin refs/heads/main`.
2. Trial merge in a scratch copy (a clone in the session scratchpad), never in
   the deploy checkout first. List the conflicts:
   `git merge --no-commit origin/main; git diff --name-only --diff-filter=U`.
3. Use a real `git merge origin/main`, never a rebase: our history is
   hundreds of commits ahead and `fork/main` is never rewritten.
4. Per conflict:
   - take upstream's version of the lines;
   - re-add our one-line `// addons` hook;
   - move any inline code of ours into the addons file. This is the prevention
     fix: it stops the same conflict next time. Report why each conflict
     happened and how it is prevented; propose bigger prevention moves as
     separate commits after the merge.
5. Where upstream deleted or rewrote code we had ported or changed, take
   theirs.
6. Any feature loss gets the user's specific yes, item by item: what goes,
   the commit it came from, what replaces it, and what changes. Live browser
   behaviour is never on that list.
7. Follow `AGENTS.addons.md` for translation files, translation counts and
   removed UI flows.
8. Verify:
   - TS server: tsc and tests, in a node container;
   - CLI: tsc and tests;
   - Rust: checks on the rust:1.99 image (host 1.94 fails upstream's rpc.rs),
     plus `make -C packages/happy-server-rs upstream-check`;
   - `make -C selfhost elevenlabs-server-test` and
     `make -C selfhost voice-agent-test`;
   - iOS: build on prep-air, only with the user's OK for that build, through
     `make -C packages/happy-ios ios-build-device`; test the live browser first.
9. Merge commit message: one paragraph per group (what was taken, what of ours
   was kept, moved or dropped).
10. Update the memory file `upstream-merge-2026-11.md` (or its successor)
    with the intake: upstream tip, merge commit, decisions, drops, test state.

## 6. Never

- Push to `origin`. Pushes go `git push fork HEAD:main`, never forced, and
  only when the user asks.
- Rewrite history to undo, or use `git reset`, `git revert` or
  `git checkout` to throw work away. Move files to `./trash/TIMESTAMP_description/`
  and commit the fix forward.
- Mention Claude, Happy or AI in a commit message, even as a product name,
  and add no trailers (no Co-Authored-By). Check as its own step, before any
  push: `git log --format=%B fork/main..HEAD | grep -iE 'claude|happy|\bai\b|co-authored|anthropic'`
  must print nothing.
- Call our code "fork" or "plugins". It is "addons".
- Add GitHub Actions workflows or automatic triggers.

## 7. Keeping score

**The diff map.** To review our diff from upstream, build a table per group
(live browser, voice, desktop sessions, pull to refresh, reliability fixes,
and so on) with, for each group:

- the files it adds, modifies or deletes (`git diff --name-status origin/main...HEAD`);
- the upstream churn of each modified file (90 days);
- the likelihood of a conflict next merge (churn times footprint);
- the effort to move it into addons;
- whether upstream now has an equivalent (then drop ours).

**Current state (2026-11-28).** About 307 upstream files are still modified
across iOS and the CLI. The goal is hooks only: every modified upstream file
carries nothing but `// addons` lines.

**The guard.** `make -C packages/happy-server-rs upstream-check` fails when an
upstream file changes without being listed in `docs/addons.md`'s
`touch-points` block, or changes more lines than its budget; it also runs a
`git merge-tree` trial merge and checks copied items. It diffs the whole repo,
so it currently fails with about 375 upstream-changed files outside the Rust
crate that the inventory doesn't list. That inventory gap needs fixing.

**Next step (not built yet):** extend the same idea repo-wide: one
touch-points inventory per package (iOS, CLI, Rust), a check that each
upstream file's diff is only `// addons` lines within its budget, and a
`merge-tree` trial merge against `origin/main`, run before each intake.

## 8. Known unmovable leftovers

These stay inline on purpose. Don't retry moving them.

- **Enum cases**, e.g. `Conversation`'s `case liveBrowser(id:url:)`,
  `ChatPlanner`'s and `ChatRowPlan`'s `case liveBrowser(...)`. Swift has no
  way to add a case from an extension. The `switch` clauses that must handle
  them (`MediaLoader`, `ChatPlanner`) get one line each, kept away from where
  upstream adds.
- **Struct stored fields**, e.g. `ChatRows.liveBrowser` / `liveNavigate`,
  `ChatScreenLayout`'s `composerCard` and `browser`.
  Extensions can't add stored fields, and these are value types (structs, so
  copied rather than shared), where associated objects don't work.
- **`WebSocketTunnel.open`'s signature** (`credential: String?, host:, protocols:`).
  The parameters belong to upstream's declaration. The body moved to
  `WebSocketTunnel+Addons.swift` (`upgradeHead`, `ping`), but an overload
  would have to copy the whole upgrade, which is worse than one changed line.
- **SessionComposerView's private helpers.** `layout(width:)` and `textScale`
  are widened to internal (`// addons: read by +Addons`) because the live
  browser's red line and player anchor need the composer's own layout. The
  `browserText: liveBrowserText // addons` argument in the layout call stays.
- **Overrides** (`viewWillAppear`, `viewDidDisappear`, ...) stay in the class
  body with one call line each.
