import Foundation
import HappyWire

// Our harness names and badges on home rows, kept out of SessionList.swift
// so upstream merges do not conflict there.
extension SessionAvatar {
    /// `harness(flavor:clientId:)` with `metadata.harness` read first: a
    /// desktop app session's flavor is `claude`, and only its harness says
    /// otherwise. Happy Agent still wins over both.
    public static func harness(flavor: String?, clientId: String?, harness: String?) -> Harness? {
        if clientId == "rig" { return .rig }
        if harness == ClaudeDesktopHarness.key { return .claudeDesktop }
        return Self.harness(flavor: flavor, clientId: clientId)
    }
}

extension SessionList {
    /// FlatSessionRow's `getHarnessName(session.flavor || 'claude')`.
    /// `SessionDetails.harness` is nil for Happy Agent, whose harness is
    /// Happy.
    static func addonsHarnessName(_ metadata: JSONValue?) -> String? {
        SessionDetails.harness(metadata) ?? HarnessCatalog.name("rig")
    }
}
