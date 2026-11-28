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
#endif
