#if canImport(UIKit)
import HappyCore
import HappyStore
import UIKit
#if canImport(OSLog)
import OSLog
#endif

/// The computer a chat's live browser is asked through.
@MainActor
enum LiveBrowserComputer {
    /// The computer whose screen the chat is (a Happy Agent chat). `happy`
    /// is the signed-in Happy account, whose sessions an agent's mirror is
    /// looked for in.
    case client(AgentClient, happy: AccountSession?)
    /// The paired computer a Happy session's browser runs on
    /// (`LegacyBrowserRoute`), among this app's: the one `box` names (the
    /// chat's newest browser result), else the one whose bridge says it
    /// has the chat. Never by host name, never one the person is asked for.
    case machine(AccountSession, context: AppContext, box: LiveBrowserBox?)
}

extension LiveBrowserDock {
    /// Decides the chat's computer, workspace and keys from `identity`
    /// alone, once for each chat and machine, then asks the bridge by
    /// those keys, the Happy session's first. Called again (its record
    /// read, its link changed), it decides nothing new, unless the last
    /// try found no computer or keys, or the bridge has said no link for
    /// `routeAgainAfterNoLink`. Nil stops asking.
    func route(_ identity: LiveBrowserChatIdentity?, through computer: LiveBrowserComputer) {
        guard let identity else {
            routing?.cancel()
            routing = nil
            routedFor = nil
            routedConnection = nil
            routedKeys = []
            routedEmpty = false
            noLinkSince = nil
            lookUp(keys: [])
            return
        }
        let routeKey = Self.routeKey(identity, through: computer)
        if routeKey == routedFor, routing == nil, routedEmpty || noLinkSince.map({ ContinuousClock.now - $0 >= Self.routeAgainAfterNoLink }) == true {
            // Came up empty: the computer and keys are worked out again.
            routedFor = nil
            if noLinkSince != nil { noLinkSince = .now }
        }
        if routeKey == routedFor {
            if routing == nil { chatWatch?.reconsider() }
            return
        }
        routedFor = routeKey
        routing?.cancel()
        routing = Task { @MainActor [weak self] in
            let client = await Self.client(for: identity, through: computer)
            guard let self, !Task.isCancelled, self.routedFor == routeKey else { return }
            // A chat whose computer isn't certain reads nothing: it says
            // unavailable rather than look through another computer.
            guard let client else {
                self.routedEmpty = true
                self.routedConnection = nil
                self.routedKeys = []
                self.routing = nil
                self.lookUp(keys: [])
                return
            }
            let workspace = identity.workspace
            self.routedConnection = LiveBrowserConnection(client: client) { try await workspace.find(client) }
            let keys = await Self.keys(for: identity, client: client, computer: computer, within: Self.keysTimeout)
            guard !Task.isCancelled, self.routedFor == routeKey else { return }
            self.routedKeys = keys
            self.routedEmpty = keys.isEmpty
            self.routing = nil
            Self.log(identity, keys: keys)
            self.lookUp(keys: keys)
        }
    }

    /// How long finding an agent's mirrored Happy session may take before
    /// the chat is asked for by the keys it has without it. A call to the
    /// computer that never answered held the lookup back for good: no
    /// `/live/chat` was ever asked, and the chat showed no browser.
    static let keysTimeout: Duration = .seconds(6)

    /// How long the bridge may answer no link before the chat's computer
    /// and keys are worked out again (a test makes it shorter).
    static var routeAgainAfterNoLink: Duration = .seconds(60)

    /// `keys(for:client:computer:)`, or `identity.keys()` once `limit` passes.
    private static func keys(for identity: LiveBrowserChatIdentity, client: AgentClient, computer: LiveBrowserComputer, within limit: Duration) async -> [String] {
        let fallback = identity.keys()
        do {
            let keys = try await LiveBrowserFeed.within(limit) { @MainActor in await Self.keys(for: identity, client: client, computer: computer) }
            return keys.isEmpty ? fallback : keys
        } catch {
            if Task.isCancelled { return fallback }
            LiveBrowserLog.info("live browser: finding the chat's keys took over \(limit); asking by \(fallback.count) key(s)")
            return fallback
        }
    }

    private static func routeKey(_ identity: LiveBrowserChatIdentity, through computer: LiveBrowserComputer) -> String {
        let chat = switch identity {
        case .cliSession(let record): "cli|\(record.id)|\(record.metadata?["machineId"]?.stringValue ?? "")"
        case .botSession(let record): "bot|\(record.id)|\(record.metadata?["machineId"]?.stringValue ?? "")"
        case .agent(let id, let happySession): "agent|\(id)|\(happySession ?? "")"
        }
        // A box named later (the chat's first browser result) routes again.
        guard case .machine(_, _, let box?) = computer else { return chat }
        return "\(chat)|\(box.instanceId ?? "")|\(box.host ?? "")"
    }

    /// The chat's computer: its own for an agent chat; for a Happy session,
    /// the paired computer its box is, else (no box yet) the one whose
    /// bridge has the chat. Nil, and nothing asked, when no paired
    /// computer is.
    private static func client(for identity: LiveBrowserChatIdentity, through computer: LiveBrowserComputer) async -> AgentClient? {
        switch computer {
        case .client(let client, _):
            return client
        case .machine(_, let context, let box):
            guard let record = identity.record else { return nil }
            // An agent's own chat (a bot's mirror) goes through that agent's
            // connection, whatever the box says.
            let owner = await UIViewController.legacyLinkOwner(record, context: context)
            let computers = UIViewController.legacyLinkComputers(context.account)
            // Never by the session's host or name (prep-air reports its MAC
            // as its host): the box the bridge named, else the bridge's own
            // answer below.
            let route = LegacyBrowserRoute.resolve(session: record, machine: nil, computers: computers, box: box, owner: owner, byName: false)
            switch route {
            case .computer(let id, _):
                guard let client = Session.session(for: id, context: context)?.client else {
                    LiveBrowserLog.info("live browser: the chat's computer has no connection yet; not asking")
                    return nil
                }
                return client
            case .unavailable(.noneNamed(nil)) where box == nil:
                // No box yet: every paired computer's bridge is asked for
                // the chat, and the one that has it is the chat's.
                return await holder(of: identity, among: computers, context: context)
            case .unavailable(let why):
                // No paired computer is the box: nothing is asked until one
                // is (the chat routes again when the paired computers change).
                LiveBrowserLog.info("live browser: \(Strings.Browser.unavailable(why)); not asking")
                return nil
            }
        }
    }

    /// The paired computer whose bridge has the chat (`GET /live/chat/<key>`
    /// answers), asked on all at once, by every key and origin; with
    /// several, the first in `computers`. Nil when none has it.
    private static func holder(of identity: LiveBrowserChatIdentity, among computers: [LegacyLinkComputer], context: AppContext) async -> AgentClient? {
        let clients = computers.compactMap { computer in
            Session.session(for: computer.id, context: context).map { (id: computer.id, client: $0.client) }
        }
        let keys = identity.keys(), workspace = identity.workspace, limit = Self.keysTimeout
        // A chat routed again soon after none had it is not asked again yet.
        let asked = keys.joined(separator: ",")
        if let missed = Self.missedAt[asked], ContinuousClock.now - missed < Self.askAgainAfterMiss { return nil }
        let found = await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, candidate) in clients.enumerated() {
                let client = candidate.client
                group.addTask {
                    let fetcher = BrowserFetcher(client: client) { try await workspace.find(client) }
                    defer { Task { await fetcher.stop() } }
                    for key in keys {
                        for origin in LiveBrowserLink.origins {
                            guard !Task.isCancelled, let url = LiveBrowserLink.chatURL(key: key, origin: origin) else { return (index, false) }
                            let data = try? await LiveBrowserFeed.within(limit) {
                                try await fetcher.send(method: "GET", url: url, body: nil, accept: "application/json")
                            }
                            if let data, (try? JSONDecoder().decode(LiveBrowserChat.self, from: data)) != nil { return (index, true) }
                        }
                    }
                    return (index, false)
                }
            }
            var has: [Int] = []
            for await (index, yes) in group where yes { has.append(index) }
            return has.min()
        }
        guard let found else {
            Self.missedAt[asked] = .now
            LiveBrowserLog.info("live browser: no paired computer's bridge has the chat; not asking")
            return nil
        }
        Self.missedAt[asked] = nil
        LiveBrowserLog.info("live browser: the chat's bridge is on \(clients[found].id.prefix(8))")
        return clients[found].client
    }

    /// When every computer was last asked for a chat (by its keys) and none
    /// had it, for this run of the app only.
    private static var missedAt: [String: ContinuousClock.Instant] = [:]
    static let askAgainAfterMiss: Duration = .seconds(20)

    /// The keys for `identity`: an agent's mirrored Happy session's first
    /// when it can be told (by its bot, exactly), and a bot session's agent
    /// after its own.
    private static func keys(for identity: LiveBrowserChatIdentity, client: AgentClient, computer: LiveBrowserComputer) async -> [String] {
        switch identity {
        case .cliSession:
            return identity.keys()
        case .botSession:
            guard let bot = identity.botID else { return identity.keys() }
            let agent = try? await client.liveBrowserBot(bot).agentID
            return identity.keys(agent: agent)
        case .agent(let id, let happySession):
            if happySession != nil { return identity.keys() }
            guard case .client(_, let happy?) = computer,
                  let bot = (try? await client.liveBrowserBotID(agent: id)) ?? nil else { return identity.keys() }
            let store = happy.store
            let sessions = await Task.detached(priority: .userInitiated) { (try? store.sessions()) ?? [] }.value
            let mirror = LiveBrowserMirror.happySession(bot: bot, among: sessions)
            return LiveBrowserChatIdentity.agent(id: id, happySession: mirror).keys()
        }
    }

    private static func log(_ identity: LiveBrowserChatIdentity, keys: [String]) {
#if canImport(OSLog)
        let kind: String = switch identity {
        case .cliSession: "cli session"
        case .botSession: "bot session"
        case .agent(_, let happySession): happySession == nil ? "agent" : "agent with its Happy session"
        }
        Logger(subsystem: "org.girthbass.native", category: "live-browser")
            .notice("live browser: \(kind, privacy: .public) asks by \(keys.count, privacy: .public) key(s)")
#endif
    }
}
#endif
