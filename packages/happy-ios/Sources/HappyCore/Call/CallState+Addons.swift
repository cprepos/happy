import Foundation

extension CallState {
    /// What the top call bar shows for the relay voice: connecting, or live
    /// with what is happening, whether the microphone is off and when it
    /// connected (`since`, seconds since 1970). Idle, failed and denied leave
    /// no bar; the voice sheet says why.
    public static func relay(_ voice: VoiceState, since: Double) -> CallState {
        switch voice {
        case .connecting: .connecting
        case .active(let activity, let muted): .active(CallActivity(activity), muted: muted, since: since)
        case .idle, .failed, .denied: .idle
        }
    }
}

extension CallActivity {
    public init(_ activity: VoiceActivity) {
        switch activity {
        case .listening: self = .listening
        case .userSpeaking: self = .userSpeaking
        case .agentSpeaking: self = .agentSpeaking
        }
    }
}
