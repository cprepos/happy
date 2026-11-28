#if canImport(UIKit)
import HappyCore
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
        let sessions = (try? account.store.homeSnapshot().sessions) ?? []
        guard let current = sessions.max(by: { ($0.active ? 1 : 0, $0.activeAt) < ($1.active ? 1 : 0, $1.activeAt) }) else {
            Alerts.show(Strings.Voice.unavailable, on: presenting)
            return true
        }
        start(account: account, sessionId: current.id, presenting: presenting)
        return true
    }
}
#endif
