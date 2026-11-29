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
    /// chat's newest browser result), else the chat's recorded computer
    /// (the `agentInstanceId` the CLI wrote into the session). Never by
    /// host name, never one the person is asked for.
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
        guard case .machine(_, let context, let box) = computer else { return chat }
        // A box named later (the chat's first browser result) routes again,
        // and so does a paired computer that comes, goes, connects or reads
        // its health (its instance id): the fallback to the one computer
        // with a host workspace is decided again, never kept from before.
        let paired = context.account.showsAgentConnections
            ? context.account.agentConnections.accounts.filter { !$0.revoked }
                .map { "\($0.id):\($0.instanceId ?? ""):\($0.status == .connected ? 1 : 0)" }.joined(separator: ",")
            : ""
        return "\(chat)|\(box?.instanceId ?? "")|\(box?.host ?? "")|\(paired)"
    }

    /// The chat's computer: its own for an agent chat; for a Happy session,
    /// its owner, else the paired computer its box is, else the chat's
    /// recorded computer (`LegacyBrowserRoute`); else, or when the box's or
    /// recorded computer has no host workspace (a node: every chat's
    /// browser runs on the hive's bridge), the one connected paired
    /// computer that has one. Nil, and nothing asked, when no paired
    /// computer is: with none or several with a host workspace nothing is
    /// guessed, and no name is matched. The keys stay the chat's own.
    private static func client(for identity: LiveBrowserChatIdentity, through computer: LiveBrowserComputer) async -> AgentClient? {
        switch computer {
        case .client(let client, _):
            return client
        case .machine(_, let context, let box):
            guard let record = identity.record else {
                LiveBrowserLog.info("live browser: no session record to route; not asking")
                return nil
            }
            let chat = String(record.id.prefix(8))
            // An agent's own chat (a bot's mirror) goes through that agent's
            // connection, whatever the box says.
            let owner = await UIViewController.legacyLinkOwner(record, context: context)
            let computers = UIViewController.legacyLinkComputers(context.account)
            // Never by the session's host or name (prep-air reports its MAC
            // as its host): the box the bridge named, else the computer the
            // CLI recorded for the chat.
            let named = LegacyBrowserRoute.resolve(session: record, computers: computers, box: box, owner: owner)
            let route = await fallback(named, record: record, identity: identity, owner: owner, box: box, computers: computers, context: context)
            switch route {
            case .computer(let id, _):
                guard let client = Session.session(for: id, context: context)?.client else {
                    LiveBrowserLog.info("live browser \(chat): the chat's computer \(id.prefix(8)) has no connection yet; not asking")
                    return nil
                }
                return client
            case .unavailable(let why):
                // No paired computer is the chat's: nothing is asked until
                // one is (the chat routes again when the paired computers
                // change, or its first browser result names a box).
                LiveBrowserLog.info("live browser \(chat): \(Strings.Browser.unavailable(why)); not asking")
                return nil
            }
        }
    }

    /// `named`, or the one connected paired computer with a host workspace
    /// when `named` is none (no owner, box or recorded id), or is a box's
    /// or recorded computer that answered it has no host workspace (a CLI
    /// chat's browser goes through one). The owner is never passed over.
    /// Each give-up and the fallback's choice is logged.
    private static func fallback(_ named: LegacyBrowserRoute, record: SessionRecord, identity: LiveBrowserChatIdentity, owner: String?, box: LiveBrowserBox?,
                                 computers: [LegacyLinkComputer], context: AppContext) async -> LegacyBrowserRoute {
        let chat = String(record.id.prefix(8))
        let namedID: String?
        switch named {
        case .computer(let id, _):
            // The owner's, or a bot's chat (it goes through its bot's
            // agent's workspace, not a host workspace): as named.
            guard id != owner, case .folder = identity.workspace else { return named }
            namedID = id
        case .unavailable(.noneNamed):
            namedID = nil
        case .unavailable:
            return named
        }
        let clients = computers.compactMap { computer in
            Session.session(for: computer.id, context: context).map { (id: computer.id, client: $0.client) }
        }
        // The named computer first: one with a host workspace is the route,
        // and no other computer is asked.
        if let namedID, let own = clients.first(where: { $0.id == namedID }),
           await LegacyBrowserHostComputers.find(among: [own])[namedID] != false {
            return named
        }
        let hosts = await LegacyBrowserHostComputers.find(among: clients)
        let route = LegacyBrowserRoute.resolve(session: record, computers: computers, box: box, owner: owner, hostWorkspaces: hosts)
        let with = hosts.values.filter { $0 }.count
        let why = namedID.map { "its computer \($0.prefix(8)) has no host workspace" } ?? "no owner, box or recorded computer names one"
        switch route {
        case .computer(let id, _) where id == namedID:
            break
        case .computer(let id, _):
            LiveBrowserLog.info("live browser \(chat): \(why); asking through \(id.prefix(8)), the one connected computer with a host workspace")
        case .unavailable:
            LiveBrowserLog.info("live browser \(chat): \(why), and \(with) of \(clients.count) connected computer(s) have a host workspace; not guessing")
        }
        return route
    }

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
