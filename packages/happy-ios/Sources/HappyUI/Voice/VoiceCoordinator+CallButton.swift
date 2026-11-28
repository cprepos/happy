#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

extension VoiceCoordinator {
    /// The phone button on a home screen (a Happy account's, or an agent
    /// connection's): the relay voice, as the composer's microphone started
    /// it, on the account's most recently active session. The voice's
    /// context lists every session, and it follows whichever chat is opened
    /// (`focus`). Always true: the relay voice takes every call button, and
    /// says so when there is no account or no session to talk about.
    @discardableResult
    func startFromCallButton(account: AccountSession?, from presenting: UIViewController) -> Bool {
        guard let account else {
            Alerts.show(Strings.Voice.unavailable, on: presenting)
            return true
        }
        // A voice already running on this account: its sheet, as the blue
        // line opens it, the chat it follows left as it is.
        if isVoiceLive, state(for: account) != .idle {
            show(from: presenting)
            return true
        }
        let sessions = (try? account.store.homeSnapshot().sessions) ?? []
        guard let current = sessions.max(by: { ($0.active ? 1 : 0, $0.activeAt) < ($1.active ? 1 : 0, $1.activeAt) }) else {
            Alerts.show(Strings.Voice.unavailable, on: presenting)
            return true
        }
        start(account: account, sessionId: current.id, presenting: presenting)
        return true
    }

    /// Connecting or live: the blue line over the composer shows, and the
    /// header's phone is blue (`CallBarButtonItem.relayVoiceTint`).
    var isVoiceLive: Bool {
        switch state { case .connecting, .active: true; default: false }
    }
}

extension CallBarButtonItem {
    /// The header's phone while the relay voice runs: blue, as the voice
    /// line over the composer is; nil leaves the bar's own tint.
    static var relayVoiceTint: UIColor? {
        VoiceCoordinator.shared.isVoiceLive ? UIColor(Palette.iconBlue) : nil
    }
}
#endif
