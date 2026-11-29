#if canImport(UIKit)
import HappyCore
import HappyStore
import UIKit

extension UIViewController {
    /// A link from a Happy CLI chat, opened through the paired computer
    /// and host workspace `LegacyBrowserRoute` picks for the session, as
    /// its live view is: the computer the chat belongs to (`owner`, an
    /// agent's own chat, `legacyLinkOwner`), else the computer the chat's
    /// browser was created on (`box`, the chat's newest browser result),
    /// else the chat's own computer by the `agentInstanceId` the CLI
    /// recorded in the session; on it, the workspace the session's folder
    /// is in. Never by a host name or display name, and the person is
    /// never asked which. Without a paired computer the browser shows its
    /// unavailable state; with none that is the chat's, an alert says so.
    /// Nothing opens on the phone's own network.
    func openLegacyLink(_ url: URL, session record: SessionRecord?, box: LiveBrowserBox?, owner: String?, context: AppContext) {
        guard BrowserPolicy.route(url) != .system else { UIApplication.shared.open(url); return }
        let computers = Self.legacyLinkComputers(context.account)
        switch LegacyBrowserRoute.resolve(session: record, computers: computers, box: box, owner: owner) {
        case .computer(let id, let workspace):
            let session = Session.session(for: id, context: context)
            let client = session?.client
            presentBrowser(BrowserViewController(url: url, session: session, workspace: client.map { client in { try await workspace.find(client) } }))
        case .unavailable(.noComputers):
            // No paired computer: the browser says so, and asks nothing.
            LiveBrowserLog.info("link: no paired computer; showing unavailable")
            presentBrowser(BrowserViewController(url: url, session: nil))
        case .unavailable(let why):
            LiveBrowserLog.info("link: no paired computer is the chat's; not opening")
            let alert = UIAlertController(title: Strings.Browser.noBoxTitle, message: Strings.Browser.unavailable(why), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
            alert.view.accessibilityIdentifier = "relay-link-unavailable"
            present(alert, animated: true)
        }
    }

    /// The paired computer `record` belongs to outright: for a Happy Agent
    /// bot's mirrored session, the one connection that has the bot
    /// (`LegacyBrowserOwner`). Nil for any other session.
    static func legacyLinkOwner(_ record: SessionRecord?, context: AppContext) async -> String? {
        guard let record, let bot = LiveBrowserChatIdentity.session(record).botID else { return nil }
        let clients = legacyLinkComputers(context.account).compactMap { computer in
            Session.session(for: computer.id, context: context).map { (id: computer.id, client: $0.client) }
        }
        let owner = await LegacyBrowserOwner.find(bot: bot, among: clients)
        if owner == nil { LiveBrowserLog.info("link: no one paired computer has the chat's bot; routing by its box") }
        return owner
    }

    /// The paired computers a Happy CLI chat's links can go through: every
    /// agent connection still paired and shown.
    static func legacyLinkComputers(_ account: AccountController) -> [LegacyLinkComputer] {
        guard account.showsAgentConnections else { return [] }
        return account.agentConnections.accounts.filter { !$0.revoked }.map { LegacyLinkComputer(id: $0.id, name: $0.name, instanceId: $0.instanceId) }
    }
}
#endif
