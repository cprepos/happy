#if canImport(UIKit)
import HappyCore
@testable import HappyUI
import UIKit
import XCTest

/// Answers the flow's taint as told, and notes how many events the target
/// had seen at that moment. Holds no value.
@MainActor
private final class OrderedTaint {
    struct Refused: Error {}
    let target: FakeRemoteTextTarget
    let fails: Bool
    private(set) var calls = 0
    private(set) var eventsSeenAtTaint: [Int] = []

    init(target: FakeRemoteTextTarget, fails: Bool) {
        self.target = target
        self.fails = fails
    }

    var taint: DeviceSecretFlow.Taint {
        { [self] in
            calls += 1
            eventsSeenAtTaint.append(target.events.count)
            if fails { throw Refused() }
        }
    }
}

// MARK: deliverToRemote

/// `DeviceSecretFlow.deliverToRemote`: the taint first (a browser), and
/// nothing sent when it fails; then the fields in order, a Tab between two,
/// typed or through the remote clipboard; then "Sent", or why not.
///
/// The presenter is shown in a window, so the flow's alert and toast land
/// where the test can read them.
@MainActor
final class DeviceSecretDeliveryTests: XCTestCase {
    private typealias T = DeviceSecretFlowText
    private var window: UIWindow!
    private var presenter: UIViewController!
    private var target: FakeRemoteTextTarget!

    override func setUp() async throws {
        presenter = UIViewController()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = presenter
        window.isHidden = false
        presenter.view.layoutIfNeeded()
        target = FakeRemoteTextTarget()
    }

    override func tearDown() async throws {
        if let target { DeviceSecretFlow.viewerClosing(target) }
        presenter?.presentedViewController?.dismiss(animated: false)
        window?.isHidden = true
        window = nil
        presenter = nil
        target = nil
    }

    private func credential() -> Credential { Credential(username: "alice@example.com", password: "hunter2", totp: "000111") }

    private var alert: UIAlertController? { presenter.presentedViewController as? UIAlertController }

    private var toasted: [String] { window.subviews.compactMap { ($0 as? UILabel)?.text } }

    private func deliver(_ fields: DeviceSecretFlow.Fields, by delivery: DeviceSecretFlow.Delivery, credential c: Credential? = nil,
                         taint: DeviceSecretFlow.Taint?) async {
        await DeviceSecretFlow.deliverToRemote(c ?? credential(), fields, by: delivery, into: target, taint: taint, on: presenter)
    }

    // MARK: The taint

    func testARefusedTaintSendsNothingAndSaysSo() async throws {
        let probe = OrderedTaint(target: target, fails: true)
        await deliver(.both, by: .type(.both), taint: probe.taint)
        XCTAssertEqual(probe.calls, 1)
        XCTAssertEqual(target.events, [], "nothing goes in after a refused taint")
        try await waitUntil("the alert") { self.alert != nil }
        XCTAssertEqual(alert?.title, T.notSentTitle)
        XCTAssertEqual(alert?.message, T.taintFailed)
        XCTAssertFalse(toasted.contains(T.sent))
    }

    func testARefusedTaintSendsNothingByRemotePasteEither() async throws {
        let probe = OrderedTaint(target: target, fails: true)
        await deliver(.password, by: .remotePaste, taint: probe.taint)
        XCTAssertEqual(probe.calls, 1)
        XCTAssertEqual(target.events, [], "no remote clipboard after a refused taint")
        try await waitUntil("the alert") { self.alert != nil }
        XCTAssertEqual(alert?.message, T.taintFailed)
        // Nothing sent, so nothing to blank as the viewer closes.
        DeviceSecretFlow.viewerClosing(target)
        XCTAssertEqual(target.events, [])
    }

    func testTheTaintComesBeforeAnyTypedKey() async throws {
        let probe = OrderedTaint(target: target, fails: false)
        await deliver(.both, by: .type(.both), taint: probe.taint)
        XCTAssertEqual(probe.calls, 1, "one taint for the whole delivery")
        XCTAssertEqual(probe.eventsSeenAtTaint, [0], "the taint came before the first key")
        XCTAssertEqual(target.events.count, 3)
    }

    func testTheTaintComesBeforeTheRemoteClipboard() async throws {
        let probe = OrderedTaint(target: target, fails: false)
        await deliver(.password, by: .remotePaste, taint: probe.taint)
        XCTAssertEqual(probe.calls, 1)
        XCTAssertEqual(probe.eventsSeenAtTaint, [0])
        XCTAssertEqual(target.events.first, .remoteClipboard("hunter2"))
    }

    /// A desktop: no taint, straight in.
    func testWithNoTaintItGoesStraightIn() async throws {
        await deliver(.password, by: .type(.password), taint: nil)
        XCTAssertEqual(target.events, [.typed("hunter2")])
    }

    // MARK: Typing

    func testTypesUsernameTabPasswordInOrder() async throws {
        await deliver(.both, by: .type(.both), taint: OrderedTaint(target: target, fails: false).taint)
        XCTAssertEqual(target.events, [.typed("alice@example.com"), .typed("\t"), .typed("hunter2")])
        XCTAssertTrue(toasted.contains(T.sent))
        XCTAssertNil(alert)
    }

    func testTypesThePasswordAlone() async throws {
        await deliver(.password, by: .type(.password), taint: nil)
        XCTAssertEqual(target.events, [.typed("hunter2")], "no Tab, no username")
        XCTAssertTrue(toasted.contains(T.sent))
    }

    func testTypesTheUsernameAlone() async throws {
        await deliver(.username, by: .type(.username), taint: nil)
        XCTAssertEqual(target.events, [.typed("alice@example.com")], "no Tab, no password")
        XCTAssertTrue(toasted.contains(T.sent))
    }

    func testTypingNeverTouchesTheRemoteClipboard() async throws {
        await deliver(.both, by: .type(.both), taint: nil)
        XCTAssertFalse(target.events.contains { if case .remoteClipboard = $0 { return true } else { return false } })
        // And nothing is left to blank as the viewer closes.
        DeviceSecretFlow.viewerClosing(target)
        XCTAssertEqual(target.clears, 0)
    }

    /// A field the credential lacks: the sink refuses, and the flow stops
    /// quietly (no "Sent", no alert) with nothing typed.
    func testAMissingFieldStopsQuietly() async throws {
        let c = Credential(username: nil, password: "hunter2", totp: nil)
        await deliver(.username, by: .type(.username), credential: c, taint: nil)
        XCTAssertEqual(target.events, [])
        XCTAssertFalse(toasted.contains(T.sent))
        XCTAssertNil(alert)
    }

    /// The username goes, then the password is missing: the Tab between
    /// them has gone too, and the flow stops without "Sent".
    func testAMissingSecondFieldStopsAfterTheTab() async throws {
        let c = Credential(username: "alice@example.com", password: nil, totp: nil)
        await deliver(.both, by: .type(.both), credential: c, taint: nil)
        XCTAssertEqual(target.events, [.typed("alice@example.com"), .typed("\t")])
        XCTAssertFalse(toasted.contains(T.sent))
    }

    func testLeavesTheCredentialForTheFlowToWipe() async throws {
        let c = credential()
        await deliver(.both, by: .type(.both), credential: c, taint: nil)
        XCTAssertTrue(c.has(.password), "wiping is `run`'s job, after the delivery")
    }

    // MARK: Remote paste

    func testRemotePastesUsernameTabPassword() async throws {
        await deliver(.both, by: .remotePaste, taint: OrderedTaint(target: target, fails: false).taint)
        XCTAssertEqual(target.events, [.remoteClipboard("alice@example.com"), .typed("\t"), .remoteClipboard("hunter2")],
                       "each field by the remote clipboard, the Tab typed between")
        XCTAssertTrue(toasted.contains(T.sent))
    }

    func testRemotePastesThePasswordAlone() async throws {
        await deliver(.password, by: .remotePaste, taint: nil)
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2")], "never typed")
    }

    func testRemotePastesTheUsernameAlone() async throws {
        await deliver(.username, by: .remotePaste, taint: nil)
        XCTAssertEqual(target.events, [.remoteClipboard("alice@example.com")])
    }

    /// The remote paste's blanking is remembered: the viewer closing inside
    /// its 3 s blanks the remote clipboard at once.
    func testARemotePasteIsBlankedAsTheViewerCloses() async throws {
        await deliver(.password, by: .remotePaste, taint: nil)
        XCTAssertEqual(target.clears, 0)
        DeviceSecretFlow.viewerClosing(target)
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2"), .clearedRemoteClipboard])
        // Once only.
        DeviceSecretFlow.viewerClosing(target)
        XCTAssertEqual(target.clears, 1)
    }
}
#endif
