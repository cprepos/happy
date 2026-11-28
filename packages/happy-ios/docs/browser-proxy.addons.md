# Remote-only browser and artifact proxy: fork notes

These are this fork's (`cprepos/happy`) changes to `browser-proxy.md` in this
directory, which is kept as upstream's text so upstream merges apply cleanly.
Each section says where it goes and whether it replaces upstream's text or adds
to it. Where this file and `browser-proxy.md` differ, this file wins.

## Routing: Happy CLI (relay) chat links (added to upstream's Routing list)

This bullet goes in Routing after the first bullet (a chat link uses that
chat's workspace), before the `CONNECT /v0/workspaces/:id/proxy` bullet.

- A Happy CLI (relay) chat has no workspace on any agent connection, so its
  links and its live browser go through a paired computer's host fallback
  workspace, chosen by `LegacyLinkRoute` (one route for both,
  `LegacyBrowserRoute`). The answer is always the computer the chat or its
  agent runs on, a Docker host for anything in a container. The person is
  never asked, and no pick is kept. In order:
  1. The chat's own connection: a Happy Agent bot's mirrored session
     (`metadata.bot`) belongs to the one paired computer whose agent has the
     bot (`GET /v0/bots/<id>`, `LegacyBrowserOwner`). Nothing else is
     consulted.
  2. The box the request names. The bridge adds `box: {instance_id, host}`
     to every link answer and every browser tool result, and the line
     `Browser box: instance_id=<id> host=<host>` after the live link
     (`LiveBrowserBox`; the chat's newest browser result, `ChatRows+Addons`).
     `instance_id` is the host agent's health `instanceId`
     (`~/.happy/agent/instance-id`) and `host` is the host's name, both set by
     `browser.mk` on the host (`BOX_INSTANCE_ID`, `BOX_HOST`), never the
     container's. The computer whose `AgentConnection.instanceId` equals the
     id wins.
  3. Otherwise, a name match against the box's `host`, else the machine's
     `metadata.host`, else the session's own `metadata.host`; the machine's
     `displayName` only when no host is known at all. A trailing `-dev` is
     dropped, then names compare trimmed and in any case through
     `AgentName.friendly` (`prep-pro`, `prep-pro-dev`, `Prep Pro` and
     `prep-pro.local` match the node `prep-pro`). A container's own name (12
     or 64 hex digits) is never compared. Exactly one match is used.
  4. No match, or several: nothing opens. A link shows "Can't Open Link" with
     "No paired computer named <host>" (or "More than one paired computer is
     named <host>"); the live view stays unavailable. No paired computer
     (revoked and hidden ones don't count): the unavailable state, as above.
     There is no default computer.

  The pick that older builds kept (`relayLinkComputers`) is no longer read;
  sign-out still clears it.

## The browser screen: pull to refresh (replaces upstream's sentence)

In The browser screen, upstream's last sentences "There is no pull to refresh
(Steve, for both apps); the header's button reloads." are replaced, in this
fork, by the text from "Until it paints" on:

safe area, so nothing moves when the header appears. Until it paints, the
screen's surface shows through (`isOpaque = false`). Pull to refresh
reloads (this fork keeps it; upstream has only the header's button).

## Live browser card (added after The browser screen, before Native artifact viewer)

An agent's text that links `http://localhost:6090/live/<id>`, or the bridge's
LAN listener `http://192.168.2.72:6090/live/<id>` for a chat on another computer
(the id 32 lowercase hex digits; `LiveBrowserLink`, whose `origins` are the one
list of both) gets a card in the transcript
(`LiveBrowserCardView`) in place of the link: bare, `<link>` or `[words](link)`,
never in code, once per id. The card polls `GET /live/<id>/state` and
`GET /live/<id>/frame.jpg` (read by its bytes; the bridge serves PNG) every
1.5 s through `BrowserFetcher`, in the chat's workspace, only while it is on
screen. It stops when the bridge says `done` (`session_closed` among them),
`404` (ended) or `410` (expired), or the workspace refuses CONNECT with `501` (a
container workspace: the browser runs on the host). While the state is
`takeover` the card says why; a tap opens the live page in the browser screen,
whose header then has a Done that POSTs `/live/<id>/done` the same way and
closes the screen.

## Contract gaps and limits: host fallback (replaces upstream's paragraph)

This replaces upstream's paragraph starting "The daemon exposes no unscoped
host CONNECT endpoint" (whose middle says legacy relay chats can only use the
active agent connection's host fallback or show the unavailable state).

The daemon exposes no unscoped host CONNECT endpoint, so host fallback needs a
local host workspace. A Happy CLI chat's links reach a computer only through
that fallback, on the computer `LegacyLinkRoute` picks (Routing above), never
through the relay. No device-local localhost or public fallback occurs.
