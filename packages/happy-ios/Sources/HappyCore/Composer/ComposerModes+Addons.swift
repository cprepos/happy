import Foundation
import HappyWire

/// Our addons' harnesses in the composer's modes, kept out of
/// ComposerModes.swift so upstream merges do not conflict there.
extension ComposerModes {
    /// The desktop app's flavor is `claude`, but the desktop app owns its
    /// modes: nothing is offered, so nothing is sent.
    static func addonsOffersNoModes(_ metadata: JSONValue?) -> Bool {
        ClaudeDesktopHarness.isSession(metadata)
    }

    /// OpenCode's own order of permission keys for a session; nil for every
    /// other harness, which keeps upstream's.
    static func addonsPreferredPermissionKeys(
        _ flavor: String?,
        _ picks: ComposerPicks,
        _ overrides: [String: JSONValue],
        _ metadata: JSONValue?
    ) -> [String?]? {
        guard flavor == OpencodeHarness.key else { return nil }
        return OpencodeModes.preferredPermissionKeys(pick: picks.permissionMode, overrides: overrides, metadata: metadata)
    }

    /// A new session's permission pick, as an explicit OpenCode key.
    static func addonsNewSessionPermissionPick(_ agent: AgentDefaults.Agent, _ pick: String?) -> String? {
        agent == .opencode ? OpencodeModes.normalize(pick) : pick
    }
}
