#if canImport(UIKit)
import Foundation
import HappyCore
import HappyCrypto
import HappyLayout
import HappyStore
@testable import HappyUI
import UIKit
import XCTest

// Ours (addons): Settings › Password Manager (`SettingsViewController+Addons`,
// `PasswordManagerRegistry`).

private struct NoNetwork: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        throw URLError(.notConnectedToInternet)
    }
}

private struct NoSockets: WebSocketConnector {
    func connect(to url: URL) async throws -> WebSocketConnection {
        throw URLError(.notConnectedToInternet)
    }
}

private struct Unreachable: AgentTransport {
    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        throw URLError(.cannotConnectToHost)
    }
    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream {
        throw URLError(.cannotConnectToHost)
    }
    func reset() async {}
    func close() async {}
}

/// Settings' Password Manager row: a card of its own above Privacy on both
/// kinds of page, opening a page with one row per registered provider,
/// Bitwarden ticked until the user picks another, and a tap on 1Password
/// moving the tick and keeping the choice.
@MainActor
final class HostedPasswordManagerSettingsTests: XCTestCase {
    private static let rowID = "password-manager"
    private static let bitwarden = "password-manager-bitwarden"
    private static let onePassword = "password-manager-onepassword"
    private static let tick = "✓"

    override func setUp() {
        super.setUp()
        LegacyFonts.registerBundledFonts()
    }

    /// The shared registry reads `UserDefaults.standard`: each test starts
    /// with no choice kept and puts back whatever the device had.
    private func forgetTheChoice() {
        let key = PasswordManagerRegistry.defaultProviderKey
        let kept = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        addTeardownBlock { @MainActor in
            if let kept { UserDefaults.standard.set(kept, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    /// A signed-in Happy account, with `computers` agent connections.
    private func rig(computers: Int = 0) async throws -> (account: AccountController, context: AppContext, computers: [String]) {
        let account = AccountController(
            serverConfig: ServerConfig(storage: InMemoryKeyValueStore()),
            clientID: "ios/test",
            credentialStore: InMemoryCredentialStore(),
            storeDirectory: nil,
            agentTransport: { _ in Unreachable() },
            rnServerImport: { .confirmed(ServerConfig.defaultServerURL) },
            transport: NoNetwork(),
            connector: NoSockets()
        )
        try await account.signIn(Credentials(token: "t", secret: Data(repeating: 1, count: 32)))
        await account.agentConnections.setForeground(false)
        var ids: [String] = []
        for index in 0..<computers {
            let computer = try await account.agentConnections.add(
                JSONDecoder().decode(AgentConnectionCredentials.self, from: Data(#"{"address":"password-manager-test","port":1,"deviceID":"\#(UUID().uuidString)","deviceToken":"token"}"#.utf8)),
                name: "Mac \(index + 1)"
            )
            ids.append(computer.id)
            addTeardownBlock { @MainActor in
                Session.forget(computer.id)
                try? await account.agentConnections.remove(computer.id)
            }
        }
        return (account, AppContext(account: account, variant: .preview, version: "test"), ids)
    }

    private func host(_ controller: UIViewController) async throws -> (UINavigationController, UIWindow) {
        let navigation = UINavigationController(rootViewController: controller)
        AppCoordinator.applyAppearance(to: navigation.navigationBar)
        let scene = try await hostedActiveScene()
        let hostWindow = scene.keyWindow
        let window = hostedKeyWindow(in: scene, root: navigation)
        addTeardownBlock { @MainActor in
            window.rootViewController?.presentedViewController?.dismiss(animated: false)
            window.isHidden = true
            hostWindow?.makeKey()
        }
        window.layoutIfNeeded()
        return (navigation, window)
    }

    private func until(_ seconds: Double = 5, _ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func attach(_ window: UIWindow, _ name: String) {
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// How many times the registry said it changed.
    @MainActor private final class Changes: Sendable {
        var count = 0
    }

    /// The ids of the page's rows drawn with a tick.
    private func ticked(_ page: SettingsPageViewController) -> [String] {
        page.rows.joined().filter { $0.value == Self.tick }.map(\.id)
    }

    // MARK: The row

    /// On a Happy account's page and a computer's, the row is a card of its
    /// own, right above Privacy, titled Password Manager with the key icon.
    func testTheRowIsOnBothKindsOfPageAbovePrivacy() async throws {
        let (account, context, computers) = try await rig(computers: 1)
        let happy = try XCTUnwrap(account.session?.keys.anonID)
        for id in [happy, try XCTUnwrap(computers.first)] {
            let settings = SettingsViewController(context: context, computer: id)
            let (_, window) = try await host(settings)
            let shown = try await until { settings.shownRow(Self.rowID) != nil }
            XCTAssertTrue(shown, "\(id): no Password Manager row: \(settings.shownRowIDs)")
            let cards = settings.shownRowIDs
            let card = try XCTUnwrap(cards.firstIndex(of: [Self.rowID]), "\(id): not a card of its own: \(cards)")
            XCTAssertEqual(cards.indices.contains(card + 1) ? cards[card + 1] : nil, [SettingsIndex.privacySettings.id], "\(id): not right above Privacy: \(cards)")
            XCTAssertEqual(cards.joined().filter { $0 == Self.rowID }.count, 1, "\(id): shown twice")
            let row = try XCTUnwrap(settings.shownRow(Self.rowID))
            XCTAssertEqual(row.title, "Password Manager")
            XCTAssertEqual(row.icon?.glyph, "key-outline")
            XCTAssertEqual(row.icon?.tile, .teal)
            XCTAssertEqual(row.accessory, .chevron, "it opens a page")
            XCTAssertNotNil(row.action)
            window.isHidden = true
        }
        withExtendedLifetime(account) {}
    }

    // MARK: Its page, through Settings

    /// The row pushes the page; with no choice kept it ticks Bitwarden
    /// (neither app is on a simulator, so the first registered); a tap on
    /// 1Password moves the tick there, keeps the id, and is what the device
    /// secret handoff asks from then on.
    func testItsPageDefaultsToBitwardenAndPicks1Password() async throws {
        forgetTheChoice()
        let registry = PasswordManagerRegistry.shared
        let (account, context, _) = try await rig()
        let settings = SettingsViewController(context: context, computer: nil)
        let (navigation, window) = try await host(settings)
        _ = try await until { settings.shownRow(Self.rowID) != nil }
        settings.tapRow(Self.rowID)
        let opened = try await until { navigation.topViewController is SettingsPageViewController && navigation.transitionCoordinator == nil }
        XCTAssertTrue(opened, "Password Manager didn't open: \(String(describing: navigation.topViewController))")
        let page = try XCTUnwrap(navigation.topViewController as? SettingsPageViewController)
        XCTAssertEqual(page.title, "Password Manager")

        // One card, the registry's order, the footer under it.
        XCTAssertEqual(page.shownRowIDs, [[Self.bitwarden, Self.onePassword]])
        XCTAssertEqual(page.rows.joined().map(\.title), ["Bitwarden", "1Password"])
        XCTAssertEqual(page.shownFooters.count, 1)
        XCTAssertTrue(page.shownFooters.first?.contains("AutoFill") == true, "\(page.shownFooters)")
        for (rowID, providerID) in [(Self.bitwarden, "bitwarden"), (Self.onePassword, "onepassword")] {
            let row = try XCTUnwrap(page.shownRow(rowID))
            let provider = try XCTUnwrap(registry.provider(id: providerID))
            XCTAssertEqual(row.subtitle, provider.isInstalled ? "Installed" : "Not installed", rowID)
            XCTAssertEqual(row.accessory, SettingsLayout.Accessory.none, "\(rowID) is a choice, not a page")
        }

        // The default: Bitwarden.
        XCTAssertNil(registry.storedDefaultID)
        XCTAssertEqual(registry.defaultProvider.id, "bitwarden")
        XCTAssertEqual(ticked(page), [Self.bitwarden])
        attach(window, "password-manager-default")

        // Pick 1Password.
        let changes = Changes()
        let observer = NotificationCenter.default.addObserver(forName: PasswordManagerRegistry.didChange, object: registry, queue: nil) { _ in
            MainActor.assumeIsolated { changes.count += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        page.tapRow(Self.onePassword)
        XCTAssertEqual(changes.count, 1, "the pick wasn't announced")
        XCTAssertEqual(ticked(page), [Self.onePassword], "the tick didn't move")
        XCTAssertEqual(registry.defaultProvider.id, "onepassword")
        XCTAssertEqual(UserDefaults.standard.string(forKey: PasswordManagerRegistry.defaultProviderKey), "onepassword", "only the id is kept")
        attach(window, "password-manager-1password")

        // Back and in again: still 1Password.
        navigation.popViewController(animated: false)
        settings.tapRow(Self.rowID)
        let again = try await until { (navigation.topViewController as? SettingsPageViewController) !== page && navigation.topViewController is SettingsPageViewController && navigation.transitionCoordinator == nil }
        XCTAssertTrue(again)
        let reopened = try XCTUnwrap(navigation.topViewController as? SettingsPageViewController)
        XCTAssertEqual(ticked(reopened), [Self.onePassword])

        // And back to Bitwarden.
        reopened.tapRow(Self.bitwarden)
        XCTAssertEqual(ticked(reopened), [Self.bitwarden])
        XCTAssertEqual(registry.defaultProvider.id, "bitwarden")
        withExtendedLifetime(account) {}
    }

    // MARK: Its page, on a registry of its own

    /// The page reads whatever registry it is given: a fresh one on its own
    /// defaults ticks Bitwarden whatever the device chose, keeps 1Password
    /// once picked, and a new registry on those defaults still has it.
    func testThePageFollowsItsRegistry() async throws {
        let suite = "HostedPasswordManagerSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let registry = PasswordManagerRegistry(providers: [BitwardenProvider(), OnePasswordProvider()], defaults: defaults)
        let page = SettingsViewController.passwordManagerPage(registry: registry)
        _ = try await host(page)
        _ = try await until { !page.shownRowIDs.isEmpty }
        XCTAssertEqual(page.shownRowIDs, [[Self.bitwarden, Self.onePassword]])
        XCTAssertEqual(ticked(page), [Self.bitwarden])

        page.tapRow(Self.onePassword)
        XCTAssertEqual(ticked(page), [Self.onePassword])
        XCTAssertEqual(defaults.string(forKey: PasswordManagerRegistry.defaultProviderKey), "onepassword")

        let later = PasswordManagerRegistry(providers: [BitwardenProvider(), OnePasswordProvider()], defaults: defaults)
        let next = SettingsViewController.passwordManagerPage(registry: later)
        _ = try await host(next)
        _ = try await until { !next.shownRowIDs.isEmpty }
        XCTAssertEqual(ticked(next), [Self.onePassword], "the choice didn't survive a new registry")
        withExtendedLifetime((registry, later)) {}
    }
}
#endif
