#if canImport(UIKit)
import HappyCore
import UIKit

/// Our addons' harness logos for the new-session agent button, kept out of
/// NewSessionViews.swift so upstream merges do not conflict there.
extension NewSessionAgentButton {
    /// OpenCode's own logo, and Happy's for a harness this app doesn't
    /// know; nil keeps upstream's (Claude's for Claude and the desktop app).
    static func addonsLogo(_ key: String) -> String? {
        switch key {
        case OpencodeHarness.key: "icon-opencode"
        case "rig", "codex", "agy", "claude", ClaudeDesktopHarness.key: nil
        default: "logo-black"
        }
    }
}

/// A hardware keyboard's Return and its newlines while the prompt has the
/// keyboard (`SendShortcut`), hooked from the composer's overrides.
extension NewSessionComposerView {
    func sendKeyCommands(_ inherited: [UIKeyCommand]?) -> [UIKeyCommand]? {
        guard textView.isFirstResponder else { return inherited }
        return SendShortcut.commands(send: #selector(sendShortcut(_:)), newline: #selector(newlineShortcut(_:))) + (inherited ?? [])
    }

    /// Neither while an input method is composing: Return is its. Nil for
    /// any other action, which upstream's override answers.
    func sendShortcutAllows(_ action: Selector) -> Bool? {
        guard action == #selector(sendShortcut(_:)) || action == #selector(newlineShortcut(_:)) else { return nil }
        return SendShortcut.takes(in: textView)
    }

    @objc func newlineShortcut(_ sender: Any?) {
        SendShortcut.insertNewline(in: textView)
    }

    /// Send's own press, only while it can be pressed and nothing is starting.
    @objc func sendShortcut(_ sender: Any?) {
        SendShortcut.fire(allowed: sendButton.isEnabled && !sendButton.isBusy) {
            sendButton.sendActions(for: .touchUpInside)
        }
    }
}
#endif
