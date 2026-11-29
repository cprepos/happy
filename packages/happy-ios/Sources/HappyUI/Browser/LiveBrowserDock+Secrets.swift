#if canImport(UIKit)
import HappyCore
import UIKit

// Ours (addons): the device secret flow in the live browser's native viewer.
// Kept out of LiveBrowserDock.swift; it calls in twice: as the dock is made
// (the request router) and as control's native viewer is made.
//
// Isolation: nothing here holds a value. Before a device secret goes into
// the browser (typed, remote paste, or Paste of the phone clipboard), the
// bridge is told with `POST /live/<id>/taint`, no body, and nothing is sent
// unless it says the session is tainted: the agent's read-back of the page
// is then refused.

extension LiveBrowserDock {
    /// The bar's key button and the Paste guard on control's native viewer.
    func installSecrets(on viewer: LiveBrowserVNCController) {
        let taint = secretTaint()
        viewer.onBeforePaste = DeviceSecretFlow.pasteGuard(for: viewer, taint: taint)
        viewer.extraToolbarItems += [DeviceSecretFlow.keyButton { [weak self, weak viewer] item in
            guard let viewer else { return }
            let hint = self?.secretHint() ?? DeviceSecretHint()
            Task { await DeviceSecretFlow.run(hint: hint, origin: .user, target: viewer, browserTaint: taint, presenter: viewer, source: item) }
        }]
    }

    /// The site of the page the feed shows now (scheme and host, e.g.
    /// `https://github.com`), for the password manager to match its logins
    /// against; an empty hint when no page is known. The agent can steer
    /// the page, but the password manager matches the host against the
    /// item's own URIs, and the user sees it before anything is sent.
    func secretHint() -> DeviceSecretHint {
        Self.secretHint(pageURL: secretPageURL)
    }

    /// The URL of the page the feed shows now (or showed, dormant).
    var secretPageURL: String? {
        guard let phase = feed?.phase else { return nil }
        return (phase.state ?? phase.dormantState)?.url
    }

    /// `secretHint()` for a page at `pageURL`: its site, or an empty hint.
    static func secretHint(pageURL: String?) -> DeviceSecretHint {
        guard let site = DeviceSecretSite(pageURL) else { return DeviceSecretHint() }
        return DeviceSecretHint(host: site.urlString)
    }

    /// Taints the browser of the feed showing now, through the chat's
    /// computer; throws when that feed has gone (another link), so a
    /// secret meant for one browser never goes into the next.
    func secretTaint() -> DeviceSecretFlow.Taint {
        let shown = feed
        return { [weak self, weak shown] in
            guard let self, let shown, shown === self.feed, let connection = self.connect() else { throw BrowserError.unavailable }
            let transport = BrowserFetcher(client: connection.client, workspace: connection.workspace)
            do {
                try await shown.taint(through: transport)
            } catch {
                await transport.stop()
                throw error
            }
            await transport.stop()
        }
    }
}
#endif
