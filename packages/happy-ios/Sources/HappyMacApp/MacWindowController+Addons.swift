import AppKit
import HappyCore
import HappyWire

/// Our addons' harnesses in the Mac app's New Session sheet, kept out of
/// MacWindowController.swift so upstream merges do not conflict there.
extension MacWindowController {
    /// The harnesses offered: retired Gemini and OpenClaw are left out, and
    /// the desktop app is offered only while some computer reports it running.
    static func addonsAgentTitles(_ cliAvailability: [JSONValue?]) -> [String] {
        let desktop = cliAvailability.contains { ClaudeDesktopHarness.available(cliAvailability: $0) }
        return desktop ? ["claude", ClaudeDesktopHarness.key, "codex"] : ["claude", "codex"]
    }

    /// Why the picked harness can't start on the picked computer; nil when it can.
    static func addonsStartProblem(agent: String?, cliAvailability: JSONValue?) -> String? {
        guard agent == ClaudeDesktopHarness.key, !ClaudeDesktopHarness.available(cliAvailability: cliAvailability) else { return nil }
        return "\(ClaudeDesktopHarness.name) is not running with the Happy plugin on that computer."
    }

    /// Conversation > Send (⌘↩) is on while the button's own send could
    /// run and no sheet is over the window.
    func addonsCanSend(selected: Bool, busy: Bool) -> Bool {
        let conversation = root.conversation
        return selected && !busy && conversation.composer.isEditable && conversation.send.isEnabled
            && !conversation.composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && window?.attachedSheet == nil
    }
}
