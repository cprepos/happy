import Foundation
import HappyStore
import HappyWire

/// Our addons' harnesses in the user-message meta, kept out of
/// UserMessageEncoder.swift so upstream merges do not conflict there.
extension UserMessageEncoder {
    /// The desktop's Claude takes a message only between turns: one sent
    /// mid-turn waits for the Stop hook, and says so. A session that sends
    /// receipts has upstream's own mark already.
    static func addonsMarkQueuedWhileBusy(
        _ meta: inout [String: JSONValue],
        metadata: JSONValue,
        message: OutgoingMessage,
        session: SessionRecord
    ) {
        guard !SessionMetadata.sendsMessageReceipts(metadata), ClaudeDesktopHarness.isSession(metadata) else { return }
        meta["queuedWhileBusy"] = .bool(message.source != .newSession && session.thinking)
    }

    /// A flavor this app doesn't know reads no one's saved defaults.
    static func addonsKnowsFlavor(_ flavor: String) -> Bool {
        AgentDefaults.Agent(sessionFlavor: flavor) != nil
    }
}
