#if canImport(UIKit)
import HappyCore
@testable import HappyUI
import UIKit
import XCTest

/// A VNC target that never connects: the viewer under test is never shown.
private struct UnconnectedVNCTarget: VNCViewerTarget {
    var password: String { "" }
    var description: String { "UnconnectedVNCTarget" }
    func connect(_ client: AgentClient, workspaceID: String) async throws -> any BrowserStream {
        throw VNCViewerTargetError.notImplemented
    }
}

/// Counts the taint calls and answers them as told. Holds no value.
@MainActor
private final class TaintProbe {
    struct Refused: Error {}
    var calls = 0
    var fails: Bool

    init(fails: Bool) { self.fails = fails }

    var taint: DeviceSecretFlow.Taint {
        { [self] in
            calls += 1
            if fails { throw Refused() }
        }
    }
}

// MARK: The viewer's Paste guard

/// `DeviceSecretFlow.pasteGuard`: while the phone clipboard may hold a
/// device secret, a browser's Paste waits for the taint, and a refused taint
/// sends nothing (the guard has already told the controller not to paste).
///
/// These use `PhoneClipboardSink.shared`, which is fixed to
/// `UIPasteboard.general`: `pasteGuard` reads `.shared.holdsValue` and has no
/// seam for another sink. Each test leaves the general pasteboard blank.
@MainActor
final class DeviceSecretPasteGuardTests: XCTestCase {
    private var viewer: LiveBrowserVNCController!

    override func setUp() async throws {
        PhoneClipboardSink.shared.clearIfStillOurs()
        viewer = LiveBrowserVNCController(target: UnconnectedVNCTarget()) { throw VNCViewerTargetError.notImplemented }
    }

    override func tearDown() async throws {
        if let viewer { DeviceSecretFlow.viewerClosing(viewer) }
        PhoneClipboardSink.shared.clearIfStillOurs()
        viewer = nil
    }

    private func copySecretToPhone() async throws {
        try await PhoneClipboardSink.shared.deliver(Credential(username: nil, password: "hunter2", totp: nil), field: .password)
        XCTAssertTrue(PhoneClipboardSink.shared.holdsValue)
    }

    func testWithNoSecretOnTheClipboardThePasteGoesAsBefore() async throws {
        let probe = TaintProbe(fails: false)
        let guardPaste = DeviceSecretFlow.pasteGuard(for: viewer, taint: probe.taint)
        XCTAssertFalse(guardPaste(false), "the controller's own paste goes ahead")
        XCTAssertFalse(guardPaste(true))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(probe.calls, 0, "no taint without a device secret on the clipboard")
    }

    func testABrowserPasteOfASecretWaitsForTheTaint() async throws {
        try await copySecretToPhone()
        let probe = TaintProbe(fails: false)
        let guardPaste = DeviceSecretFlow.pasteGuard(for: viewer, taint: probe.taint)
        XCTAssertTrue(guardPaste(false), "the controller must not paste before the taint")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(probe.calls, 1)
    }

    func testATypedPasteOfASecretWaitsForTheTaintToo() async throws {
        try await copySecretToPhone()
        let probe = TaintProbe(fails: false)
        let guardPaste = DeviceSecretFlow.pasteGuard(for: viewer, taint: probe.taint)
        XCTAssertTrue(guardPaste(true))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(probe.calls, 1)
    }

    /// The taint fails: the guard already answered true (the controller
    /// doesn't paste), and nothing follows. `LiveBrowserVNCController` is
    /// final and its RFB client private, so what it would have sent isn't
    /// observable here: this checks the guard's answer, the one taint call,
    /// and that the phone clipboard is left as it was.
    func testARefusedTaintSendsNothing() async throws {
        try await copySecretToPhone()
        let probe = TaintProbe(fails: true)
        let guardPaste = DeviceSecretFlow.pasteGuard(for: viewer, taint: probe.taint)
        XCTAssertTrue(guardPaste(false), "a refused taint must still keep the controller from pasting")
        // The refusal's alert has no window to show in; `settledTop` gives
        // up after its 3 s.
        try await Task.sleep(for: .seconds(TestTime.budget(3.5)))
        XCTAssertEqual(probe.calls, 1)
        XCTAssertTrue(PhoneClipboardSink.shared.holdsValue)
    }

    /// A desktop has nothing to taint: the controller pastes now (the guard
    /// answers false) and a blanking follows.
    func testADesktopPasteGoesAtOnce() async throws {
        try await copySecretToPhone()
        let guardPaste = DeviceSecretFlow.pasteGuard(for: viewer, taint: nil)
        XCTAssertFalse(guardPaste(false))
        XCTAssertFalse(guardPaste(true))
    }

    func testTheGuardHoldsTheViewerWeakly() async throws {
        try await copySecretToPhone()
        var local: LiveBrowserVNCController? = LiveBrowserVNCController(target: UnconnectedVNCTarget()) {
            throw VNCViewerTargetError.notImplemented
        }
        let probe = TaintProbe(fails: false)
        let guardPaste = DeviceSecretFlow.pasteGuard(for: local!, taint: probe.taint)
        weak var gone = local
        local = nil
        guard gone == nil else { throw XCTSkip("UIKit kept the unshown controller alive; weakness not observable here") }
        XCTAssertFalse(guardPaste(false), "a closed viewer's guard does nothing")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(probe.calls, 0)
    }
}

// MARK: Desktop blanking on close

/// `viewerClosing` on a target with nothing pending does nothing.
@MainActor
final class DeviceSecretViewerClosingTests: XCTestCase {
    func testClosingWithNothingPendingSendsNothing() {
        let target = FakeRemoteTextTarget()
        DeviceSecretFlow.viewerClosing(target)
        XCTAssertEqual(target.events, [])
    }
}

// MARK: The router's helpers

private protocol FindMarker: AnyObject {}
private final class MarkedParent: UIViewController, FindMarker {}

@MainActor
final class DeviceSecretRouterTests: XCTestCase {
    func testFindWalksUpTheResponderChain() {
        let parent = MarkedParent()
        let child = UIViewController()
        parent.addChild(child)
        parent.view.addSubview(child.view)
        child.didMove(toParent: parent)
        XCTAssertTrue(DeviceSecretFlow.find((any FindMarker).self, from: child) === parent)
        XCTAssertTrue(DeviceSecretFlow.find((any FindMarker).self, from: parent) === parent)
    }

    func testFindGivesNilWhenNothingUpTheChainMatches() {
        let lone = UIViewController()
        _ = lone.view
        XCTAssertNil(DeviceSecretFlow.find((any FindMarker).self, from: lone))
    }

    func testNoPendingDesktopRequestByDefault() {
        XCTAssertNil(DeviceSecretFlow.takePendingDesktop(machineId: "nope-\(UUID().uuidString)", owner: nil))
    }
}

// MARK: PasswordManagerRegistry

@MainActor
private final class FakeProvider: PasswordManagerProvider {
    let id: String
    let displayName: String
    var isInstalled: Bool

    init(id: String, installed: Bool) {
        self.id = id
        self.displayName = id.capitalized
        self.isInstalled = installed
    }

    func requestCredential(hint: DeviceSecretHint, origin: DeviceSecretOrigin, presenter: any SecretPresenter) async throws -> Credential {
        throw PasswordManagerError.cancelled
    }
}

/// The password manager choice: providers in order, the stored default
/// when registered, else the first installed, else the first.
@MainActor
final class PasswordManagerRegistryTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "PasswordManagerRegistryTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults?.removePersistentDomain(forName: suite)
        defaults = nil
    }

    func testKeepsProvidersInRegistrationOrder() {
        let registry = PasswordManagerRegistry(providers: [FakeProvider(id: "a", installed: false), FakeProvider(id: "b", installed: false)], defaults: defaults)
        XCTAssertEqual(registry.providers.map(\.id), ["a", "b"])
        XCTAssertEqual(registry.provider(id: "b")?.id, "b")
        XCTAssertNil(registry.provider(id: "c"))
    }

    func testRegisteringTheSameIdReplacesItInPlace() {
        let registry = PasswordManagerRegistry(providers: [FakeProvider(id: "a", installed: false), FakeProvider(id: "b", installed: false)], defaults: defaults)
        let replacement = FakeProvider(id: "a", installed: true)
        registry.register(replacement)
        XCTAssertEqual(registry.providers.map(\.id), ["a", "b"])
        XCTAssertTrue(registry.provider(id: "a") === replacement)
        registry.register(FakeProvider(id: "c", installed: false))
        XCTAssertEqual(registry.providers.map(\.id), ["a", "b", "c"])
    }

    func testDefaultIsTheFirstInstalledWithNoChoice() {
        let registry = PasswordManagerRegistry(providers: [FakeProvider(id: "a", installed: false), FakeProvider(id: "b", installed: true)], defaults: defaults)
        XCTAssertNil(registry.storedDefaultID)
        XCTAssertEqual(registry.defaultProvider.id, "b")
    }

    func testDefaultIsTheFirstWhenNoneIsInstalled() {
        let registry = PasswordManagerRegistry(providers: [FakeProvider(id: "a", installed: false), FakeProvider(id: "b", installed: false)], defaults: defaults)
        XCTAssertEqual(registry.defaultProvider.id, "a")
    }

    func testAStoredChoiceWinsEvenIfNotInstalled() {
        let registry = PasswordManagerRegistry(providers: [FakeProvider(id: "a", installed: true), FakeProvider(id: "b", installed: false)], defaults: defaults)
        registry.setDefault(id: "b")
        XCTAssertEqual(registry.storedDefaultID, "b")
        XCTAssertEqual(defaults.string(forKey: PasswordManagerRegistry.defaultProviderKey), "b")
        XCTAssertEqual(registry.defaultProvider.id, "b")
    }

    func testSetDefaultIgnoresAnUnregisteredId() {
        let registry = PasswordManagerRegistry(providers: [FakeProvider(id: "a", installed: true)], defaults: defaults)
        registry.setDefault(id: "nope")
        XCTAssertNil(registry.storedDefaultID)
        XCTAssertEqual(registry.defaultProvider.id, "a")
    }

    func testAStoredIdNoLongerRegisteredFallsBack() {
        defaults.set("gone", forKey: PasswordManagerRegistry.defaultProviderKey)
        let registry = PasswordManagerRegistry(providers: [FakeProvider(id: "a", installed: false), FakeProvider(id: "b", installed: true)], defaults: defaults)
        XCTAssertEqual(registry.storedDefaultID, "gone")
        XCTAssertEqual(registry.defaultProvider.id, "b")
    }

    func testClearDefaultForgetsTheChoice() {
        let registry = PasswordManagerRegistry(providers: [FakeProvider(id: "a", installed: true), FakeProvider(id: "b", installed: false)], defaults: defaults)
        registry.setDefault(id: "b")
        registry.clearDefault()
        XCTAssertNil(registry.storedDefaultID)
        XCTAssertEqual(registry.defaultProvider.id, "a")
    }

    func testStoresOnlyTheId() {
        let registry = PasswordManagerRegistry(providers: [FakeProvider(id: "a", installed: true)], defaults: defaults)
        registry.setDefault(id: "a")
        let stored = defaults.persistentDomain(forName: suite) ?? [:]
        XCTAssertEqual(stored.keys.sorted(), [PasswordManagerRegistry.defaultProviderKey])
        XCTAssertEqual(stored[PasswordManagerRegistry.defaultProviderKey] as? String, "a")
    }

    func testChangesArePosted() {
        let registry = PasswordManagerRegistry(providers: [FakeProvider(id: "a", installed: true), FakeProvider(id: "b", installed: false)], defaults: defaults)
        final class Count: @unchecked Sendable { var value = 0 }
        let posts = Count()
        let observer = NotificationCenter.default.addObserver(forName: PasswordManagerRegistry.didChange, object: registry, queue: nil) { _ in
            posts.value += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        registry.setDefault(id: "b")
        registry.setDefault(id: "nope") // ignored: no post
        registry.clearDefault()
        registry.register(FakeProvider(id: "c", installed: false))
        XCTAssertEqual(posts.value, 3)
    }

    func testTheAppsRegistryOffersBitwardenThenOnePassword() {
        XCTAssertEqual(PasswordManagerRegistry.shared.providers.map(\.id), ["bitwarden", "onepassword"])
    }
}
#endif
