#if canImport(UIKit)
import HappyCore
@testable import HappyUI
import UIKit
import UniformTypeIdentifiers
import XCTest

// MARK: Fakes shared by the device secret tests

/// A viewer that records what the sinks send it, in order. Test-only: it
/// keeps the values so the test can check them.
@MainActor
final class FakeRemoteTextTarget: RemoteTextTarget {
    enum Event: Equatable {
        case typed(String)
        case remoteClipboard(String)
        case clearedRemoteClipboard
    }

    private(set) var events: [Event] = []

    func typeText(_ s: String) { events.append(.typed(s)) }
    func sendRemoteClipboard(_ s: String) { events.append(.remoteClipboard(s)) }
    func clearRemoteClipboard() { events.append(.clearedRemoteClipboard) }

    var clears: Int { events.filter { $0 == .clearedRemoteClipboard }.count }
}

/// Sleeps for real: for the one real-clock check of `RemoteClipboardSink`,
/// and for what should *not* happen in a while.
@MainActor
private func pause(_ seconds: Double) async throws {
    try await Task.sleep(for: .seconds(seconds))
}

/// Polls `condition` on the main actor, and fails when it isn't met in
/// about 5 s.
@MainActor
func waitUntil(_ what: String = "condition", file: StaticString = #filePath, line: UInt = #line,
               _ condition: () -> Bool) async throws {
    for _ in 0..<500 where !condition() {
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(condition(), "\(what) not met in time", file: file, line: line)
}

/// A clock for `RemoteClipboardSink` the test moves by hand: each sleep
/// waits until `wakeFirst` or `wakeAll`. Holds no value.
@MainActor
final class ManualSleep {
    private(set) var asked: [Duration] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var pending: Int { waiting.count }

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] duration in await self.wait(duration) }
    }

    private func wait(_ duration: Duration) async {
        asked.append(duration)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiting.append(continuation)
        }
    }

    func wakeFirst() {
        guard !waiting.isEmpty else { return }
        waiting.removeFirst().resume()
    }

    func wakeAll() {
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }
}

// MARK: deliverString

@MainActor
final class DeviceSecretDeliverStringTests: XCTestCase {
    func testHandsTheFieldAsAString() throws {
        let c = Credential(username: "alice", password: "pässwörd🔑", totp: nil)
        XCTAssertEqual(try c.deliverString(.username) { $0 }, "alice")
        XCTAssertEqual(try c.deliverString(.password) { $0 }, "pässwörd🔑")
    }

    func testAMissingOrWipedFieldThrowsFieldMissing() {
        let c = Credential(username: nil, password: "pw", totp: nil)
        XCTAssertThrowsError(try c.deliverString(.username) { _ in XCTFail("must not run") }) {
            XCTAssertEqual($0 as? SecretSinkError, .fieldMissing)
        }
        c.wipe()
        XCTAssertThrowsError(try c.deliverString(.password) { _ in XCTFail("must not run") }) {
            XCTAssertEqual($0 as? SecretSinkError, .fieldMissing)
        }
    }
}

// MARK: TypeIntoViewerSink

/// Types exactly the one field as key events: no clipboard, nothing added.
@MainActor
final class TypeIntoViewerSinkTests: XCTestCase {
    private func credential() -> Credential { Credential(username: "alice@example.com", password: "hunter2", totp: "000111") }

    func testTypesTheUsername() async throws {
        let target = FakeRemoteTextTarget()
        try await TypeIntoViewerSink(target: target).deliver(credential(), field: .username)
        XCTAssertEqual(target.events, [.typed("alice@example.com")])
    }

    func testTypesThePassword() async throws {
        let target = FakeRemoteTextTarget()
        try await TypeIntoViewerSink(target: target).deliver(credential(), field: .password)
        XCTAssertEqual(target.events, [.typed("hunter2")])
    }

    /// The flow's "username, then password" is username, Tab, password
    /// (`DeviceSecretFlow.deliverToRemote`, see DeviceSecretDeliveryTests): the sink adds no key of
    /// its own (no Tab, no Return) around a field, so the Tab the flow types
    /// between them is the only one.
    func testAddsNoKeysAroundAField() async throws {
        let target = FakeRemoteTextTarget()
        let c = credential()
        let sink = TypeIntoViewerSink(target: target)
        try await sink.deliver(c, field: .username)
        target.typeText("\t")
        try await sink.deliver(c, field: .password)
        XCTAssertEqual(target.events, [.typed("alice@example.com"), .typed("\t"), .typed("hunter2")])
    }

    func testNeverTouchesTheRemoteClipboard() async throws {
        let target = FakeRemoteTextTarget()
        let c = credential()
        for field in CredentialField.allCases {
            try await TypeIntoViewerSink(target: target).deliver(c, field: field)
        }
        try await pause(TestTime.budget(0.2))
        XCTAssertFalse(target.events.contains { if case .remoteClipboard = $0 { return true } else { return false } })
        XCTAssertEqual(target.clears, 0)
    }

    func testAMissingFieldThrowsAndTypesNothing() async {
        let target = FakeRemoteTextTarget()
        let c = Credential(username: nil, password: "pw", totp: nil)
        do {
            try await TypeIntoViewerSink(target: target).deliver(c, field: .username)
            XCTFail("expected fieldMissing")
        } catch {
            XCTAssertEqual(error as? SecretSinkError, .fieldMissing)
        }
        XCTAssertEqual(target.events, [])
    }

    func testAWipedCredentialThrowsAndTypesNothing() async {
        let target = FakeRemoteTextTarget()
        let c = credential()
        c.wipe()
        do {
            try await TypeIntoViewerSink(target: target).deliver(c, field: .password)
            XCTFail("expected fieldMissing")
        } catch {
            XCTAssertEqual(error as? SecretSinkError, .fieldMissing)
        }
        XCTAssertEqual(target.events, [])
    }

    func testAClosedViewerThrowsTargetGone() async {
        var target: FakeRemoteTextTarget? = FakeRemoteTextTarget()
        let sink = TypeIntoViewerSink(target: target!)
        weak var gone = target
        target = nil
        XCTAssertNil(gone, "the sink must hold its viewer weakly")
        do {
            try await sink.deliver(credential(), field: .password)
            XCTFail("expected targetGone")
        } catch {
            XCTAssertEqual(error as? SecretSinkError, .targetGone)
        }
    }

    func testLeavesTheCredentialHeld() async throws {
        let c = credential()
        // Held here: the sink keeps its viewer only weakly, so a temporary
        // would be gone (targetGone) before the delivery.
        let target = FakeRemoteTextTarget()
        try await TypeIntoViewerSink(target: target).deliver(c, field: .password)
        XCTAssertEqual(target.events, [.typed("hunter2")])
        // Wiping is the flow's job, after the whole delivery.
        XCTAssertTrue(c.has(.password))
    }
}

// MARK: RemoteClipboardSink

/// Cut text (with the viewer's Ctrl+V), then an empty clipboard
/// `clearAfter` (3 s) later. The Ctrl+V itself is
/// `LiveBrowserVNCController.sendRemoteClipboard`'s, past the
/// `RemoteTextTarget` seam: the sink's part is the one
/// `sendRemoteClipboard` call. One check runs on the real clock; the rest
/// move a `ManualSleep` by hand.
@MainActor
final class RemoteClipboardSinkTests: XCTestCase {
    private func credential() -> Credential { Credential(username: "alice", password: "hunter2", totp: nil) }

    func testClearsAfterThreeSeconds() {
        XCTAssertEqual(RemoteClipboardSink.clearAfter, .seconds(3))
    }

    /// The real clock, as the app runs it.
    func testSendsTheFieldThenBlanksItThreeSecondsLater() async throws {
        let target = FakeRemoteTextTarget()
        let sink = RemoteClipboardSink(target: target)
        try await sink.deliver(credential(), field: .password)
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2")], "sent at once, never typed")

        try await pause(2)
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2")], "not blanked before 3 s")

        try await pause(1 + TestTime.budget(1.5))
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2"), .clearedRemoteClipboard])
        withExtendedLifetime(sink) {}
    }

    func testWaitsClearAfterThenBlanks() async throws {
        let target = FakeRemoteTextTarget()
        let clock = ManualSleep()
        let sink = RemoteClipboardSink(target: target, sleep: clock.sleep)
        try await sink.deliver(credential(), field: .password)
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2")], "sent at once, never typed")

        try await waitUntil { clock.pending == 1 }
        XCTAssertEqual(clock.asked, [RemoteClipboardSink.clearAfter])
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2")], "not blanked before the wait is up")

        clock.wakeFirst()
        try await waitUntil { target.clears == 1 }
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2"), .clearedRemoteClipboard])
        withExtendedLifetime(sink) {}
    }

    func testSendsTheUsernameToo() async throws {
        let target = FakeRemoteTextTarget()
        let sink = RemoteClipboardSink(target: target, sleep: ManualSleep().sleep)
        try await sink.deliver(credential(), field: .username)
        XCTAssertEqual(target.events.first, .remoteClipboard("alice"))
        sink.clearNow()
    }

    /// A second field inside the first one's 3 s: the first's blanking is
    /// skipped, so it doesn't wipe the second value early; the second's
    /// blanking comes 3 s after it.
    func testALaterDeliveryPutsOffTheBlanking() async throws {
        let target = FakeRemoteTextTarget()
        let clock = ManualSleep()
        let sink = RemoteClipboardSink(target: target, sleep: clock.sleep)
        let c = credential()
        try await sink.deliver(c, field: .username)
        try await waitUntil { clock.pending == 1 }
        try await sink.deliver(c, field: .password)
        try await waitUntil { clock.pending == 2 }

        // The first one's wait is up, not the second's.
        clock.wakeFirst()
        try await pause(0.2)
        XCTAssertEqual(target.events, [.remoteClipboard("alice"), .remoteClipboard("hunter2")])

        clock.wakeFirst()
        try await waitUntil { target.clears == 1 }
        XCTAssertEqual(target.events, [.remoteClipboard("alice"), .remoteClipboard("hunter2"), .clearedRemoteClipboard])
        withExtendedLifetime(sink) {}
    }

    func testClearNowBlanksAtOnceAndOnlyOnce() async throws {
        let target = FakeRemoteTextTarget()
        let clock = ManualSleep()
        let sink = RemoteClipboardSink(target: target, sleep: clock.sleep)
        try await sink.deliver(credential(), field: .password)
        sink.clearNow()
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2"), .clearedRemoteClipboard])

        // The scheduled one is skipped.
        try await waitUntil { clock.pending == 1 }
        clock.wakeAll()
        try await pause(0.2)
        XCTAssertEqual(target.clears, 1)
        withExtendedLifetime(sink) {}
    }

    /// Unstructured: the blanking still happens when the flow lets the sink
    /// go right after delivering.
    func testBlanksEvenWhenTheSinkIsLetGo() async throws {
        let target = FakeRemoteTextTarget()
        let clock = ManualSleep()
        var sink: RemoteClipboardSink? = RemoteClipboardSink(target: target, sleep: clock.sleep)
        try await sink?.deliver(credential(), field: .password)
        sink = nil

        try await waitUntil { clock.pending == 1 }
        clock.wakeAll()
        try await waitUntil { target.clears == 1 }
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2"), .clearedRemoteClipboard])
    }

    func testBlanksEvenWhenTheCallersTaskIsCancelled() async throws {
        let target = FakeRemoteTextTarget()
        let clock = ManualSleep()
        let sink = RemoteClipboardSink(target: target, sleep: clock.sleep)
        let c = credential()
        // Cancelled before it runs: the delivery still goes, and its blanking
        // (an unstructured task, not a child) isn't cancelled with it.
        let task = Task { @MainActor in try await sink.deliver(c, field: .password) }
        task.cancel()
        try await task.value

        try await waitUntil { clock.pending == 1 }
        clock.wakeAll()
        try await waitUntil { target.clears == 1 }
        XCTAssertEqual(target.events, [.remoteClipboard("hunter2"), .clearedRemoteClipboard])
    }

    func testAMissingFieldSendsNothingAndSchedulesNoBlanking() async throws {
        let target = FakeRemoteTextTarget()
        let clock = ManualSleep()
        let sink = RemoteClipboardSink(target: target, sleep: clock.sleep)
        do {
            try await sink.deliver(Credential(username: nil, password: "pw", totp: nil), field: .username)
            XCTFail("expected fieldMissing")
        } catch {
            XCTAssertEqual(error as? SecretSinkError, .fieldMissing)
        }
        try await pause(0.2)
        XCTAssertEqual(clock.pending, 0, "no blanking scheduled")
        XCTAssertEqual(clock.asked, [])
        XCTAssertEqual(target.events, [])
    }

    func testAClosedViewerThrowsTargetGone() async {
        var target: FakeRemoteTextTarget? = FakeRemoteTextTarget()
        let clock = ManualSleep()
        let sink = RemoteClipboardSink(target: target!, sleep: clock.sleep)
        weak var gone = target
        target = nil
        XCTAssertNil(gone, "the sink must hold its viewer weakly")
        do {
            try await sink.deliver(credential(), field: .password)
            XCTFail("expected targetGone")
        } catch {
            XCTAssertEqual(error as? SecretSinkError, .targetGone)
        }
        XCTAssertEqual(clock.asked, [], "nothing sent, nothing to blank")
        // And clearNow on a gone viewer is a no-op.
        sink.clearNow()
    }
}

// MARK: PhoneClipboardSink

/// The phone clipboard sink, on a named pasteboard of its own rather than
/// the general one. `.localOnly` and the 60 s `.expirationDate` are write
/// options UIPasteboard doesn't read back, so `writeOptions(now:)`, the
/// options the write passes, is checked directly.
@MainActor
final class PhoneClipboardSinkTests: XCTestCase {
    private var pasteboard: UIPasteboard!

    override func setUp() async throws {
        pasteboard = UIPasteboard.withUniqueName()
    }

    override func tearDown() async throws {
        if let pasteboard { UIPasteboard.remove(withName: pasteboard.name) }
        pasteboard = nil
    }

    func testLifetimeIsOneMinute() {
        XCTAssertEqual(PhoneClipboardSink.lifetime, 60)
    }

    func testWritesLocalOnlyForOneMinute() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let options = PhoneClipboardSink.writeOptions(now: now)
        XCTAssertEqual(options[.localOnly] as? Bool, true, "never on Universal Clipboard")
        XCTAssertEqual(options[.expirationDate] as? Date, now.addingTimeInterval(60))
        XCTAssertEqual(options.count, 2, "no other option")
    }

    func testPutsTheFieldOnTheClipboardAsPlainText() async throws {
        let sink = PhoneClipboardSink(pasteboard: pasteboard)
        XCTAssertFalse(sink.holdsValue)
        try await sink.deliver(Credential(username: "alice", password: "hunter2", totp: nil), field: .password)
        XCTAssertTrue(sink.holdsValue)
        XCTAssertEqual(pasteboard.string, "hunter2")
        XCTAssertEqual(pasteboard.items.count, 1)
        XCTAssertTrue(pasteboard.contains(pasteboardTypes: [UTType.utf8PlainText.identifier]))
    }

    func testCopiesTheUsername() async throws {
        let sink = PhoneClipboardSink(pasteboard: pasteboard)
        try await sink.deliver(Credential(username: "alice", password: "hunter2", totp: nil), field: .username)
        XCTAssertEqual(pasteboard.string, "alice")
    }

    func testClearIfStillOursBlanksOurValue() async throws {
        let sink = PhoneClipboardSink(pasteboard: pasteboard)
        try await sink.deliver(Credential(username: nil, password: "hunter2", totp: nil), field: .password)
        sink.clearIfStillOurs()
        XCTAssertFalse(sink.holdsValue)
        XCTAssertNil(pasteboard.string)
        XCTAssertTrue(pasteboard.items.isEmpty)
    }

    func testLeavesWhatTheUserCopiedSince() async throws {
        let sink = PhoneClipboardSink(pasteboard: pasteboard)
        try await sink.deliver(Credential(username: nil, password: "hunter2", totp: nil), field: .password)
        pasteboard.string = "the user's own text"
        XCTAssertFalse(sink.holdsValue, "a later write means the value is no longer ours")
        sink.clearIfStillOurs()
        XCTAssertEqual(pasteboard.string, "the user's own text")
    }

    func testAMissingFieldThrowsAndWritesNothing() async {
        let sink = PhoneClipboardSink(pasteboard: pasteboard)
        pasteboard.string = "before"
        do {
            try await sink.deliver(Credential(username: nil, password: "pw", totp: nil), field: .username)
            XCTFail("expected fieldMissing")
        } catch {
            XCTAssertEqual(error as? SecretSinkError, .fieldMissing)
        }
        XCTAssertFalse(sink.holdsValue)
        XCTAssertEqual(pasteboard.string, "before")
    }

    func testClearWithNothingOursIsANoOp() {
        let sink = PhoneClipboardSink(pasteboard: pasteboard)
        pasteboard.string = "unrelated"
        sink.clearIfStillOurs()
        XCTAssertEqual(pasteboard.string, "unrelated")
    }
}
#endif
