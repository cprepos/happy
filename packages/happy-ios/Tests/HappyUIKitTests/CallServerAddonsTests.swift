#if canImport(UIKit)
import AVFAudio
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

    func testOurServerHasNoCallLengthOrSilenceLimit() throws {
        let server = try XCTUnwrap(CallServer.endpoints(tokenURL: token, liveKitURL: liveKit))
        let timing = CallServer.timing(server: server)
        XCTAssertEqual(timing.callLimit, CallServer.forever)
        XCTAssertEqual(timing.silenceWarning, CallServer.forever)
        XCTAssertEqual(timing.silenceEnd, CallServer.forever)
        // A day of quiet, minute by minute: no warning, no end, no fresh-call offer.
        var cues = CallCues(timing: timing, since: 0)
        for minute in 1...(24 * 60) {
            XCTAssertNil(cues.next(CallCues.Moment(now: Double(minute) * 60)), "minute \(minute)")
        }
    }

    func testAStockBuildKeepsUpstreamTiming() {
        XCTAssertEqual(CallServer.timing(server: nil), CallCues.Timing())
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

    // MARK: Our server's calls are unlimited

    func testOurServerMeansUnlimitedWhateverTheBuildsMinutes() throws {
        let server = try XCTUnwrap(CallServer.endpoints(tokenURL: token, liveKitURL: liveKit))
        XCTAssertEqual(CallServer.unlimitedSeconds, 1_000_000 * 60)
        XCTAssertEqual(CallServer.seconds(server: server, minutes: nil), CallServer.unlimitedSeconds)
        XCTAssertEqual(CallServer.seconds(server: server, minutes: 999 * 60), CallServer.unlimitedSeconds)
        // Without our server: the build's minutes, else upstream's limits.
        XCTAssertEqual(CallServer.seconds(server: nil, minutes: 999 * 60), 999 * 60)
        XCTAssertNil(CallServer.seconds(server: nil, minutes: nil))
    }

    @MainActor
    func testUnlimitedTimeNeverRunsOutNorCuesTheEnd() {
        let now: Double = 1_800_000_000
        let month = ProMonth(start: now - 86_400, end: now + 86_400)
        for period: ProMonth? in [nil, month] {
            let allowance = CallServer.allowance(seconds: CallServer.unlimitedSeconds, store: UsageStore(), period: { period })
            XCTAssertEqual(allowance.total, CallServer.unlimitedSeconds, String(describing: period))
            // A month of calls around the clock still leaves almost all of it.
            allowance.record(call: "long", from: now - 29 * 86_400, to: now)
            XCTAssertGreaterThan(allowance.remaining(at: now), CallServer.unlimitedSeconds - 30 * 86_400, String(describing: period))
            XCTAssertEqual(allowance.freeAgain(after: now), now, String(describing: period))
            // The agent never warns that the time is running out...
            var cues = CallCues(since: now)
            let left = allowance.remaining(at: now)
            XCTAssertNil(cues.next(CallCues.Moment(now: now + 60, allowanceLeft: left, allowanceTotal: allowance.total)))
            // ...and upstream's one-hour call still offers a fresh call, never time used up.
            cues.heard(at: now + 3_299)
            XCTAssertEqual(cues.next(CallCues.Moment(now: now + 3_300, allowanceLeft: left, allowanceTotal: allowance.total)),
                           .cue(.callEnding(reason: .callLimit, in: 290, restart: true)))
        }
    }

    // MARK: Our server's calls go on with the phone locked

    func testOurServerWithTheAudioModeKeepsTheCallInTheBackground() throws {
        let server = try XCTUnwrap(CallServer.endpoints(tokenURL: token, liveKitURL: liveKit))
        XCTAssertTrue(CallServer.keepsCallInBackground(server: server, backgroundModes: ["audio", "remote-notification"]))
        XCTAssertTrue(CallServer.keepsCallInBackground(server: server, backgroundModes: ["audio"]))
        // Without the audio mode iOS suspends the app anyway: upstream's end.
        XCTAssertFalse(CallServer.keepsCallInBackground(server: server, backgroundModes: ["remote-notification"]))
        XCTAssertFalse(CallServer.keepsCallInBackground(server: server, backgroundModes: nil))
        XCTAssertFalse(CallServer.keepsCallInBackground(server: server, backgroundModes: "audio"))
        // A stock build, on ElevenLabs: upstream's end, whatever its modes.
        XCTAssertFalse(CallServer.keepsCallInBackground(server: nil, backgroundModes: ["audio", "remote-notification"]))
    }

    func testTheTestBundleIsAStockBuild() {
        // The test host names no server, so it behaves as upstream does.
        XCTAssertNil(CallServer.configuredEndpoints)
        XCTAssertFalse(CallServer.keepsCallInBackground)
        XCTAssertTrue(CallServer.endsCall(on: UIApplication.didEnterBackgroundNotification))
    }

    func testOnlyGoingToTheBackgroundIsKept() {
        let background = UIApplication.didEnterBackgroundNotification
        let reset = AVAudioSession.mediaServicesWereResetNotification
        XCTAssertFalse(CallServer.endsCall(on: background, keepsInBackground: true))
        XCTAssertTrue(CallServer.endsCall(on: background, keepsInBackground: false))
        // A media services reset still ends the call either way.
        XCTAssertTrue(CallServer.endsCall(on: reset, keepsInBackground: true))
        XCTAssertTrue(CallServer.endsCall(on: reset, keepsInBackground: false))
    }

    /// The app's real Info.plists: every variant declares the audio mode, so
    /// a build of ours with a server keeps its calls through a lock.
    func testEveryVariantDeclaresTheAudioBackgroundMode() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let server = try XCTUnwrap(CallServer.endpoints(tokenURL: token, liveKitURL: liveKit))
        for variant in ["Development", "Preview", "Production"] {
            let data = try Data(contentsOf: package.appendingPathComponent("App/Info-\(variant).plist"))
            let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], variant)
            XCTAssertTrue(CallServer.keepsCallInBackground(server: server, backgroundModes: info["UIBackgroundModes"]), variant)
        }
    }
}

/// A call ledger of the test's own, never the device's defaults.
private final class UsageStore: CallUsageStore, @unchecked Sendable {
    private var usage = CallUsage()
    func load() -> CallUsage { usage }
    func save(_ usage: CallUsage) { self.usage = usage }
}
#endif
