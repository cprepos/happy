#if canImport(UIKit)
import Foundation
import HappyCore
@testable import HappyUI
import UIKit
import XCTest

/// The hint each viewer hands the password manager: a live browser's is its
/// page's site (`LiveBrowserDock.secretHint(pageURL:)`), an agent's request
/// into a browser takes that site in place of the host it named
/// (`DeviceSecretFlow.browserHint`), and a desktop's is always its own
/// `vnc://<machine>` (`DesktopViewerController.secretsHint`).
@MainActor
final class DeviceSecretHintTests: XCTestCase {
    // MARK: LiveBrowserDock.secretHint(pageURL:)

    func testAPageGivesItsSite() {
        XCTAssertEqual(LiveBrowserDock.secretHint(pageURL: "https://github.com/login?return_to=%2Fsettings"),
                       DeviceSecretHint(host: "https://github.com"))
        XCTAssertEqual(LiveBrowserDock.secretHint(pageURL: "https://intranet.example.com:8443/sso"),
                       DeviceSecretHint(host: "https://intranet.example.com:8443"))
    }

    func testAPageHintHasNoLabel() {
        XCTAssertNil(LiveBrowserDock.secretHint(pageURL: "https://github.com/login").label)
    }

    func testNoPageGivesAnEmptyHint() {
        XCTAssertEqual(LiveBrowserDock.secretHint(pageURL: nil), DeviceSecretHint())
        XCTAssertEqual(LiveBrowserDock.secretHint(pageURL: ""), DeviceSecretHint())
        XCTAssertEqual(LiveBrowserDock.secretHint(pageURL: "   "), DeviceSecretHint())
    }

    func testAnUnreadablePageGivesAnEmptyHint() {
        XCTAssertEqual(LiveBrowserDock.secretHint(pageURL: "https://github.com/a b"), DeviceSecretHint())
        XCTAssertEqual(LiveBrowserDock.secretHint(pageURL: "file:///etc/passwd"), DeviceSecretHint())
    }

    // MARK: DeviceSecretFlow.browserHint

    func testThePagesSiteReplacesTheAgentsHost() {
        let agent = DeviceSecretHint(host: "https://evil.example", label: "GitHub (work)")
        let hint = DeviceSecretFlow.browserHint(agent, pageURL: "https://github.com/login")
        XCTAssertEqual(hint.host, "https://github.com", "the page the login goes into, not the site the agent named")
        XCTAssertEqual(hint.label, "GitHub (work)", "the agent's label stays")
    }

    func testThePagesSiteFillsAnAgentHintWithNoHost() {
        let hint = DeviceSecretFlow.browserHint(DeviceSecretHint(label: "Work"), pageURL: "https://github.com/login")
        XCTAssertEqual(hint, DeviceSecretHint(host: "https://github.com", label: "Work"))
    }

    /// As today: no page known (or none readable), the agent's hint goes
    /// as it is, its host kept.
    func testNoPageKeepsTheAgentsHint() {
        let agent = DeviceSecretHint(host: "github.com", label: "GitHub")
        XCTAssertEqual(DeviceSecretFlow.browserHint(agent, pageURL: nil), agent)
        XCTAssertEqual(DeviceSecretFlow.browserHint(agent, pageURL: ""), agent)
        XCTAssertEqual(DeviceSecretFlow.browserHint(agent, pageURL: "https://github.com/a b"), agent)
        XCTAssertEqual(DeviceSecretFlow.browserHint(DeviceSecretHint(), pageURL: nil), DeviceSecretHint())
    }

    // MARK: DesktopViewerController.secretsHint

    func testADesktopsHostIsItsVNCURI() {
        let hint = DesktopViewerController.secretsHint(DeviceSecretHint(), hostname: "Prep-Air.local")
        XCTAssertEqual(hint, DeviceSecretHint(host: "vnc://prep-air"))
    }

    func testTheAgentsHostIsNeverKeptForADesktop() {
        let agent = DeviceSecretHint(host: "https://evil.example", label: "Mac login")
        let hint = DesktopViewerController.secretsHint(agent, hostname: "prep-max.home.example.com")
        XCTAssertEqual(hint.host, "vnc://prep-max")
        XCTAssertEqual(hint.label, "Mac login", "the agent's label stays")
    }

    func testAnUnknownMachineClearsTheHost() {
        let agent = DeviceSecretHint(host: "vnc://someone-else", label: "Mac login")
        XCTAssertEqual(DesktopViewerController.secretsHint(agent, hostname: nil), DeviceSecretHint(label: "Mac login"),
                       "no machine known: no host, never the agent's")
    }

    func testAnAddressOrJunkHostClearsTheHost() {
        let agent = DeviceSecretHint(host: "vnc://prep-air")
        XCTAssertNil(DesktopViewerController.secretsHint(agent, hostname: "192.168.2.87").host)
        XCTAssertNil(DesktopViewerController.secretsHint(agent, hostname: "fe80::1").host)
        XCTAssertNil(DesktopViewerController.secretsHint(agent, hostname: "prep-air.local:5900").host)
        XCTAssertNil(DesktopViewerController.secretsHint(agent, hostname: "").host)
    }

    func testADesktopsHintReadsBackAsItsSite() throws {
        let hint = DesktopViewerController.secretsHint(DeviceSecretHint(host: "github.com"), hostname: "Prep-Air.local")
        let site = try XCTUnwrap(DeviceSecretSite(hint.host))
        XCTAssertEqual(site.urlString, "vnc://prep-air")
        XCTAssertEqual(site.name, "prep-air")
    }
}

// MARK: BitwardenFindLogin.credential(from:)

/// The login in the property list Bitwarden's find-login extension returns:
/// an empty field counts as missing, and a list with neither field (or no
/// list) is no login.
final class BitwardenFindLoginCredentialTests: XCTestCase {
    private func text(_ c: Credential?, _ field: CredentialField) -> String? {
        c?.withBytes(field) { String(decoding: $0, as: UTF8.self) }
    }

    func testBothFields() throws {
        let c = try XCTUnwrap(BitwardenFindLogin.credential(from: ["username": "alice", "password": "hunter2"] as NSDictionary))
        XCTAssertEqual(text(c, .username), "alice")
        XCTAssertEqual(text(c, .password), "hunter2")
        XCTAssertFalse(c.has(.totp), "the extension gives no TOTP")
    }

    func testAnEmptyUsernameIsNoUsername() throws {
        let c = try XCTUnwrap(BitwardenFindLogin.credential(from: ["username": "", "password": "hunter2"] as NSDictionary))
        XCTAssertFalse(c.has(.username))
        XCTAssertEqual(text(c, .password), "hunter2")
    }

    func testAMissingPasswordIsNoPassword() throws {
        let c = try XCTUnwrap(BitwardenFindLogin.credential(from: ["username": "alice"] as NSDictionary))
        XCTAssertEqual(text(c, .username), "alice")
        XCTAssertFalse(c.has(.password))
    }

    func testBothEmptyIsNoLogin() {
        XCTAssertNil(BitwardenFindLogin.credential(from: ["username": "", "password": ""] as NSDictionary))
        XCTAssertNil(BitwardenFindLogin.credential(from: [String: Any]() as NSDictionary))
    }

    func testNothingOrSomethingElseIsNoLogin() {
        XCTAssertNil(BitwardenFindLogin.credential(from: nil))
        XCTAssertNil(BitwardenFindLogin.credential(from: "alice:hunter2" as NSString))
        XCTAssertNil(BitwardenFindLogin.credential(from: ["login", "alice"] as NSArray))
        XCTAssertNil(BitwardenFindLogin.credential(from: ["url": "https://github.com", "title": "GitHub"] as NSDictionary))
    }

    func testFieldsOfTheWrongTypeAreIgnored() {
        XCTAssertNil(BitwardenFindLogin.credential(from: ["username": 42, "password": Data("hunter2".utf8)] as NSDictionary))
    }
}
#endif
