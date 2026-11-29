#if canImport(UIKit)
import HappyCore
@testable import HappyUI
import UIKit
import XCTest

/// The site a device secret is asked for (`DeviceSecretSite`): scheme and
/// host (and port) of a page, a `vnc://<machine>` URI, or a bare host; and
/// the desktop viewer's `secretsHostname`, which turns a machine's host into
/// the bare name its `vnc://` URI uses.
@MainActor
final class DeviceSecretSiteTests: XCTestCase {
    // MARK: DeviceSecretSite

    func testAPageURLKeepsSchemeAndHostOnly() throws {
        let site = try XCTUnwrap(DeviceSecretSite("https://github.com/login?return_to=%2Fsettings#top"))
        XCTAssertEqual(site.urlString, "https://github.com")
        XCTAssertEqual(site.name, "github.com")
    }

    func testSchemeAndHostAreLowercased() throws {
        let site = try XCTUnwrap(DeviceSecretSite("HTTPS://GitHub.COM/Login"))
        XCTAssertEqual(site.urlString, "https://github.com")
        XCTAssertEqual(site.name, "github.com")
    }

    func testAPortIsKept() throws {
        let site = try XCTUnwrap(DeviceSecretSite("https://intranet.example.com:8443/sso/start"))
        XCTAssertEqual(site.urlString, "https://intranet.example.com:8443")
        XCTAssertEqual(site.name, "intranet.example.com")
    }

    func testUserInfoIsDropped() throws {
        let site = try XCTUnwrap(DeviceSecretSite("https://someone:pw@example.com/x"))
        XCTAssertEqual(site.urlString, "https://example.com")
        XCTAssertFalse(site.urlString.contains("pw"))
    }

    func testAVNCURIStaysVNC() throws {
        let site = try XCTUnwrap(DeviceSecretSite("vnc://prep-air"))
        XCTAssertEqual(site.urlString, "vnc://prep-air")
        XCTAssertEqual(site.name, "prep-air")
    }

    func testABareHostIsTakenAsHTTPS() throws {
        let site = try XCTUnwrap(DeviceSecretSite("github.com"))
        XCTAssertEqual(site.urlString, "https://github.com")
        XCTAssertEqual(site.name, "github.com")
        XCTAssertEqual(DeviceSecretSite("github.com/login")?.urlString, "https://github.com")
        XCTAssertEqual(DeviceSecretSite("Example.org:8080")?.urlString, "https://example.org:8080")
    }

    func testSurroundingWhitespaceIsTrimmed() {
        XCTAssertEqual(DeviceSecretSite("  https://github.com/login \n")?.urlString, "https://github.com")
        XCTAssertEqual(DeviceSecretSite("\tgithub.com\n")?.urlString, "https://github.com")
    }

    func testRefusesNothingEmptyOrBlank() {
        XCTAssertNil(DeviceSecretSite(nil))
        XCTAssertNil(DeviceSecretSite(""))
        XCTAssertNil(DeviceSecretSite("   "))
        XCTAssertNil(DeviceSecretSite("\n\t "))
    }

    func testRefusesInnerWhitespace() {
        XCTAssertNil(DeviceSecretSite("git hub.com"))
        XCTAssertNil(DeviceSecretSite("https://github.com/a b"))
        XCTAssertNil(DeviceSecretSite("github.com\tevil.com"))
    }

    func testRefusesControlCharacters() {
        XCTAssertNil(DeviceSecretSite("github.com\u{0007}"))
        XCTAssertNil(DeviceSecretSite("https://github.com/\u{0000}"))
        XCTAssertNil(DeviceSecretSite("https://git\u{001B}hub.com"))
        XCTAssertNil(DeviceSecretSite("https://github.com\u{007F}"))
        // NEL (U+0085) in the middle: a newline the trim leaves inside.
        XCTAssertNil(DeviceSecretSite("https://github.com/\u{0085}x"))
    }

    func testRefusesMoreThan2048Characters() {
        let prefix = "https://example.com/"
        let atLimit = prefix + String(repeating: "a", count: 2048 - prefix.count)
        XCTAssertEqual(atLimit.count, 2048)
        XCTAssertEqual(DeviceSecretSite(atLimit)?.urlString, "https://example.com")
        XCTAssertNil(DeviceSecretSite(atLimit + "a"))
        XCTAssertNil(DeviceSecretSite(String(repeating: "a", count: 5000) + ".com"))
    }

    func testRefusesAURLWithNoHost() {
        XCTAssertNil(DeviceSecretSite("https://"))
        XCTAssertNil(DeviceSecretSite("vnc://"))
        XCTAssertNil(DeviceSecretSite("file:///etc/passwd"))
    }

    // MARK: DesktopViewerController.secretsHostname

    func testLocalHostnameGivesTheBareLowercasedName() {
        XCTAssertEqual(DesktopViewerController.secretsHostname("Prep-Air.local"), "prep-air")
        XCTAssertEqual(DesktopViewerController.secretsHostname("prep-pro.local."), "prep-pro")
        XCTAssertEqual(DesktopViewerController.secretsHostname("  PREP-MAX.local\n"), "prep-max")
    }

    func testFQDNGivesItsFirstLabel() {
        XCTAssertEqual(DesktopViewerController.secretsHostname("prep-air.home.example.com"), "prep-air")
        XCTAssertEqual(DesktopViewerController.secretsHostname("build01.ci.example.org"), "build01")
    }

    func testABareHostnameStaysAsItIs() {
        XCTAssertEqual(DesktopViewerController.secretsHostname("prep-ml"), "prep-ml")
        XCTAssertEqual(DesktopViewerController.secretsHostname("Mac2"), "mac2")
    }

    func testIPv4GivesNil() {
        XCTAssertNil(DesktopViewerController.secretsHostname("192.168.2.87"))
        XCTAssertNil(DesktopViewerController.secretsHostname("10.0.0.1"))
        XCTAssertNil(DesktopViewerController.secretsHostname("127.0.0.1"))
    }

    func testIPv6GivesNil() {
        XCTAssertNil(DesktopViewerController.secretsHostname("::1"))
        XCTAssertNil(DesktopViewerController.secretsHostname("fe80::1c2b:3cff:fe4d:5e6f"))
        XCTAssertNil(DesktopViewerController.secretsHostname("fe80::1%en0"))
        XCTAssertNil(DesktopViewerController.secretsHostname("[2001:db8::1]"))
        XCTAssertNil(DesktopViewerController.secretsHostname("2001:db8::beef"))
    }

    func testAHostWithAPortGivesNil() {
        XCTAssertNil(DesktopViewerController.secretsHostname("prep-air.local:5900"))
    }

    func testJunkGivesNil() {
        XCTAssertNil(DesktopViewerController.secretsHostname(""))
        XCTAssertNil(DesktopViewerController.secretsHostname("   "))
        XCTAssertNil(DesktopViewerController.secretsHostname("..."))
        XCTAssertNil(DesktopViewerController.secretsHostname("---"))
        XCTAssertNil(DesktopViewerController.secretsHostname("prep_air.local"))
        XCTAssertNil(DesktopViewerController.secretsHostname("prep air.local"))
        XCTAssertNil(DesktopViewerController.secretsHostname("café.local"))
        XCTAssertNil(DesktopViewerController.secretsHostname("vnc://prep-air"))
        XCTAssertNil(DesktopViewerController.secretsHostname("prep-air/evil"))
        XCTAssertNil(DesktopViewerController.secretsHostname("préparé"))
    }

    /// What `runSecretFlow` hands the flow for a desktop: the hint's host is
    /// `vnc://<hostname>`, which reads back as that site, whatever host the
    /// agent named.
    func testADesktopsSiteIsItsVNCURI() throws {
        let name = try XCTUnwrap(DesktopViewerController.secretsHostname("Prep-Air.local"))
        let site = try XCTUnwrap(DeviceSecretSite("vnc://\(name)"))
        XCTAssertEqual(site.urlString, "vnc://prep-air")
        XCTAssertEqual(site.name, "prep-air")
    }
}
#endif
