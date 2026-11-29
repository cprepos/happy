#if canImport(UIKit)
import HappyCore

// Our addons for `WarmChats`: a kept chat whose read failed, or whose
// start never finished, is read again at once when a screen opens it or
// the app comes back to it, rather than at the read's next backoff (up to
// 30 s), or never for a start whose claim failed.
extension WarmChats {
    /// Reads `chat` again if its read failed or never finished; nothing
    /// if it is read or being read (`Conversation.retryLoad`).
    func retry(_ chat: Chat) {
        let conversation = chat.conversation
        Task { await conversation.retryLoad() }
    }

    /// Back in the foreground: the chats a screen shows that failed to
    /// read, or never finished, are read again; the rest come back with
    /// the ranking.
    func retryShown() {
        for chat in chats.values where !chat.watchers.isEmpty { retry(chat) }
    }
}
#endif
