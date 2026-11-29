import Foundation

/// The paired computer a Happy session belongs to outright: a Happy
/// Agent's bot, mirrored to a Happy session (`metadata.bot`), is that
/// agent's own chat, so its links and live browser go through that agent's
/// connection, with no question and no match by name (`LegacyLinkRoute`).
public enum LegacyBrowserOwner {
    /// The one paired computer among `clients` that has `bot`
    /// (`GET /v0/bots/<id>` answers); nil when none does, or more than one,
    /// or none answers within `limit`.
    public static func find(bot: String, among clients: [(id: String, client: AgentClient)], within limit: Duration = .seconds(4)) async -> String? {
        guard BrowserPolicy.validID(bot), !clients.isEmpty else { return nil }
        let owners = await withTaskGroup(of: String?.self) { group in
            for (id, client) in clients {
                group.addTask {
                    let found = try? await LiveBrowserFeed.within(limit) { try await client.liveBrowserBot(bot) }
                    return found != nil ? id : nil
                }
            }
            var owners: [String] = []
            for await id in group { if let id { owners.append(id) } }
            return owners
        }
        return owners.count == 1 ? owners[0] : nil
    }
}

/// Which paired computers have a host workspace for a chat's browser to go
/// through. Every chat's browser runs on the hive's bridge, whatever
/// computer the chat is on, so a node's chat (its own computer has no host
/// workspace) or a chat that names no computer is asked through the one
/// paired computer that does (`LegacyLinkRoute.hostWorkspaceFallback`),
/// by the chat's own key.
public enum LegacyBrowserHostComputers {
    /// Each of `clients` that answered `GET /v0/workspaces` within `limit`:
    /// true when it lists an active local host workspace with a folder,
    /// false when it lists none. One that did not answer is absent.
    public static func find(among clients: [(id: String, client: AgentClient)], within limit: Duration = .seconds(4)) async -> [String: Bool] {
        guard !clients.isEmpty else { return [:] }
        return await withTaskGroup(of: (String, Bool?).self) { group in
            for (id, client) in clients {
                group.addTask {
                    let has = try? await LiveBrowserFeed.within(limit) { try await client.hasHostWorkspace() }
                    return (id, has)
                }
            }
            var found: [String: Bool] = [:]
            for await (id, has) in group { if let has { found[id] = has } }
            return found
        }
    }
}
