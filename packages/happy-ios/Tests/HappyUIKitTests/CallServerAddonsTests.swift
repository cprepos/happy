#if canImport(UIKit)
import HappyCore
@testable import HappyUI
import XCTest

/// The call's own server (CallServer+Addons.swift) is used only when the
/// build names both addresses, each one usable; anything else keeps the SDK
/// on ElevenLabs.
final class CallServerAddonsTests: XCTestCase {
    private let token = "https://happy.example.test/elevenlabs/v1/convai/conversation/token"
    private let liveKit = "wss://happy.example.test/elevenlabs"

    func testBothAddressesAreUsed() throws {
        let endpoints = try XCTUnwrap(CallServer.endpoints(tokenURL: token, liveKitURL: liveKit))
        XCTAssertEqual(endpoints.tokenURL.absoluteString, token)
        XCTAssertEqual(endpoints.liveKitURL, liveKit)
    }

    func testLocalPlainAddressesAreUsed() throws {
        let endpoints = try XCTUnwrap(CallServer.endpoints(tokenURL: " http://192.168.2.10:8080/token\n", liveKitURL: "ws://192.168.2.56:7880"))
        XCTAssertEqual(endpoints.tokenURL.absoluteString, "http://192.168.2.10:8080/token")
        XCTAssertEqual(endpoints.liveKitURL, "ws://192.168.2.56:7880")
    }

    func testEitherMissingKeepsElevenLabs() {
        XCTAssertNil(CallServer.endpoints(tokenURL: nil, liveKitURL: nil))
        XCTAssertNil(CallServer.endpoints(tokenURL: token, liveKitURL: nil))
        XCTAssertNil(CallServer.endpoints(tokenURL: nil, liveKitURL: liveKit))
        XCTAssertNil(CallServer.endpoints(tokenURL: "", liveKitURL: liveKit))
        XCTAssertNil(CallServer.endpoints(tokenURL: token, liveKitURL: "  "))
    }

    func testUnusableValuesKeepElevenLabs() {
        // An unexpanded build setting, a value of the wrong type, no host, the wrong scheme.
        XCTAssertNil(CallServer.endpoints(tokenURL: "$(HAPPY_CALL_TOKEN_URL)", liveKitURL: liveKit))
        XCTAssertNil(CallServer.endpoints(tokenURL: token, liveKitURL: "$(HAPPY_CALL_LIVEKIT_URL)"))
        XCTAssertNil(CallServer.endpoints(tokenURL: 42, liveKitURL: liveKit))
        XCTAssertNil(CallServer.endpoints(tokenURL: "https:///token", liveKitURL: liveKit))
        XCTAssertNil(CallServer.endpoints(tokenURL: "happy.example.test/token", liveKitURL: liveKit))
        XCTAssertNil(CallServer.endpoints(tokenURL: "wss://happy.example.test/token", liveKitURL: liveKit))
        XCTAssertNil(CallServer.endpoints(tokenURL: token, liveKitURL: "https://happy.example.test/elevenlabs"))
    }

    func testTheKeysAreTheOnesTheBuildScriptWrites() {
        XCTAssertEqual(CallServer.tokenURLInfoKey, "HappyCallTokenURL")
        XCTAssertEqual(CallServer.liveKitURLInfoKey, "HappyCallLiveKitURL")
        XCTAssertEqual(CallServer.minutesInfoKey, "HappyCallMinutes")
    }

    func testTheBuildsMinutesAreReadAsSeconds() {
        XCTAssertEqual(CallServer.seconds(minutes: "999"), 999 * 60)
        XCTAssertEqual(CallServer.seconds(minutes: " 1\n"), 60)
        // Absent, empty, unexpanded, not a positive whole number, not text: upstream's limits.
        for value: Any? in [nil, "", "  ", "$(HAPPY_CALL_MINUTES)", "0", "-5", "1.5", "ten", 999] {
            XCTAssertNil(CallServer.seconds(minutes: value), String(describing: value))
        }
    }

    @MainActor
    func testTheBuildsMinutesReplaceBothTheFreeAndThePaidTime() {
        let now: Double = 1_800_000_000
        let month = ProMonth(start: now - 86_400, end: now + 86_400)
        for period: ProMonth? in [nil, month] {
            let allowance = CallServer.allowance(seconds: 999 * 60, store: UsageStore(), period: { period })
            XCTAssertEqual(allowance.total, 999 * 60, String(describing: period))
            XCTAssertEqual(allowance.remaining(at: now), 999 * 60, String(describing: period))
            allowance.record(call: "a", from: now - 600, to: now)
            XCTAssertEqual(allowance.remaining(at: now), 989 * 60, String(describing: period))
            // Upstream's rolling 30 days: the call is back once it is past them.
            XCTAssertEqual(allowance.remaining(at: now + CallAllowance.window), 999 * 60, String(describing: period))
        }
    }

    @MainActor
    func testWithoutMinutesUpstreamsLimitsApply() {
        let now: Double = 1_800_000_000
        let month = ProMonth(start: now - 86_400, end: now + 86_400)
        XCTAssertEqual(CallServer.allowance(seconds: nil, store: UsageStore(), period: { nil }).total, CallAllowance.freeSeconds)
        XCTAssertEqual(CallServer.allowance(seconds: nil, store: UsageStore(), period: { month }).total, CallAllowance.paidSeconds)
    }
}

/// A call ledger of the test's own, never the device's defaults.
private final class UsageStore: CallUsageStore, @unchecked Sendable {
    private var usage = CallUsage()
    func load() -> CallUsage { usage }
    func save(_ usage: CallUsage) { self.usage = usage }
}
#endif
