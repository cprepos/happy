import Foundation
import HappyCore
#if canImport(ElevenLabs)
import ElevenLabs
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Our addition to the call: points upstream's unchanged ElevenLabs call
/// (`ElevenLabsCallConnection`) at our own ElevenLabs-compatible server
/// instead of ElevenLabs, kept out of the call's own files so upstream
/// merges do not conflict there. The server's two addresses come from the
/// build's Info.plist (scripts/call-server-plist.sh writes them). A build
/// without both keys changes nothing: the SDK keeps ElevenLabs.
public enum CallServer {
    /// Info.plist key of the token route the SDK asks before each call
    /// (`GET <url>?agent_id=…`, answering `{"token": …}`).
    public static let tokenURLInfoKey = "HappyCallTokenURL"
    /// Info.plist key of the LiveKit address the call's media goes to.
    public static let liveKitURLInfoKey = "HappyCallLiveKitURL"
    /// Info.plist key of the build's call minutes (`SELFHOST_CALL_MINUTES`),
    /// used only by a build without our server (`allowance(period:)`).
    public static let minutesInfoKey = "HappyCallMinutes"

    /// The build's call time, in seconds, or nil when the build names none
    /// (upstream's limits then apply).
    public static var allowanceSeconds: TimeInterval? {
        seconds(minutes: Bundle.main.object(forInfoDictionaryKey: minutesInfoKey))
    }

    /// A positive whole number of minutes, as the build writes it (text),
    /// in seconds; anything else (absent, empty, unexpanded, zero, negative,
    /// not text) is nil.
    static func seconds(minutes value: Any?) -> TimeInterval? {
        guard let text = value as? String, let minutes = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              minutes > 0 else { return nil }
        return TimeInterval(minutes) * 60
    }

    /// Call time on our own server: a million minutes in upstream's rolling
    /// 30 days, which hold only 43,200, so it never runs out.
    /// Upstream's mid-call warning, cutoff and paywall all follow the
    /// allowance, so none of them come up.
    public static let unlimitedSeconds: TimeInterval = 1_000_000 * 60

    /// The call's allowance: unlimited (`unlimitedSeconds`) when the build
    /// sends its calls to our server (`endpoints`, as `start()` reads
    /// them); otherwise upstream's (`period` decides free or paid), or,
    /// when the build names its minutes, those minutes in upstream's
    /// rolling 30 days whatever `period` says, in place of both the free
    /// 20 minutes and the paid month's hours.
    @MainActor
    public static func allowance(period: @escaping @MainActor () -> ProMonth?) -> CallAllowance {
        allowance(seconds: seconds(server: configuredEndpoints, minutes: allowanceSeconds), period: period)
    }

    /// The seconds `allowance(period:)` gives: unlimited with our server,
    /// else the build's minutes (nil: upstream's limits).
    static func seconds(server: Endpoints?, minutes: TimeInterval?) -> TimeInterval? {
        server != nil ? unlimitedSeconds : minutes
    }

    @MainActor
    static func allowance(seconds: TimeInterval?, store: any CallUsageStore = DefaultsCallUsageStore(),
                          period: @escaping @MainActor () -> ProMonth?) -> CallAllowance {
        guard let seconds else { return CallAllowance(store: store, period: period) }
        return CallAllowance(store: store, free: seconds, period: { nil })
    }

    /// Where the SDK's calls go, once read from the build.
    struct Endpoints: Equatable {
        let tokenURL: URL
        let liveKitURL: String
    }

    /// Hands the build's server to the SDK. Once at launch is enough: the
    /// SDK reads its global configuration as each conversation starts.
    @MainActor
    public static func start() {
        #if canImport(ElevenLabs)
        guard let endpoints = configuredEndpoints else { return }
        ElevenLabs.configure(ElevenLabs.Configuration(apiEndpoint: endpoints.tokenURL, websocketUrl: endpoints.liveKitURL))
        #endif
    }

    /// The build's server, from its Info.plist, or nil when it names none.
    static var configuredEndpoints: Endpoints? {
        let info = Bundle.main
        return endpoints(tokenURL: info.object(forInfoDictionaryKey: tokenURLInfoKey),
                         liveKitURL: info.object(forInfoDictionaryKey: liveKitURLInfoKey))
    }

    /// Both addresses, or nil unless both are usable: an http(s) token URL
    /// and a ws(s) LiveKit URL, each with a host. An absent, empty or
    /// unexpanded (`$(…)`) value is nil, so the SDK keeps its defaults.
    static func endpoints(tokenURL: Any?, liveKitURL: Any?) -> Endpoints? {
        guard let token = url(tokenURL, schemes: ["https", "http"]),
              let liveKit = url(liveKitURL, schemes: ["wss", "ws"]) else { return nil }
        return Endpoints(tokenURL: token, liveKitURL: liveKit.absoluteString)
    }

    private static func url(_ value: Any?, schemes: Set<String>) -> URL? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let url = URL(string: text), let scheme = url.scheme?.lowercased(), schemes.contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    // MARK: No limit on one call's length

    /// Ten years, in seconds: far past any call, so a limit set to it never comes.
    public static let forever: Double = 10 * 365 * 24 * 3600

    /// The call's cue timing (`CallCues`): with our server (`configuredEndpoints`)
    /// no call ends by its length or by silence, and the agent is never told it
    /// will, since our agent has neither ElevenLabs' one-hour
    /// `max_duration_seconds` nor its silence timeout. A stock build keeps
    /// upstream's default.
    public static var timing: CallCues.Timing {
        timing(server: configuredEndpoints)
    }

    static func timing(server: Endpoints?) -> CallCues.Timing {
        var timing = CallCues.Timing()
        guard server != nil else { return timing }
        // The silence warning only says the call will end: neither comes.
        timing.silenceWarning = forever
        timing.silenceEnd = forever
        // The one-call limit, its "start a new call" offer before it, and the
        // drop it would explain (`CallSession.dropped`) all follow `callLimit`.
        timing.callLimit = forever
        return timing
    }

    // MARK: The call goes on with the phone locked

    /// Whether a live call keeps going when the app leaves the screen
    /// (locking the phone, or another app in front): true when the build
    /// sends its calls to our server (`configuredEndpoints`) and declares the
    /// `audio` background mode, which keeps the call's audio and microphone
    /// running with the screen off. A stock build (neither) ends the call in
    /// the background, as upstream does.
    public static var keepsCallInBackground: Bool {
        keepsCallInBackground(server: configuredEndpoints,
                              backgroundModes: Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes"))
    }

    static func keepsCallInBackground(server: Endpoints?, backgroundModes: Any?) -> Bool {
        server != nil && ((backgroundModes as? [String])?.contains("audio") ?? false)
    }

    #if canImport(UIKit)
    /// Whether one of upstream's stop notifications (`CallController`) ends
    /// the call: all of them do, except going to the background while the
    /// call is kept there (`keepsCallInBackground`). A media services reset
    /// still ends it; interruptions and a lost route have their own
    /// observers and are left as upstream has them.
    static func endsCall(on name: Notification.Name, keepsInBackground: Bool = keepsCallInBackground) -> Bool {
        !(name == UIApplication.didEnterBackgroundNotification && keepsInBackground)
    }
    #endif
}
