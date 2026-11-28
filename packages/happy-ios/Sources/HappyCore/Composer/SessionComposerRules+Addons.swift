import Foundation
import HappyWire

/// Our addons' harnesses in the chat composer's rules, kept out of
/// SessionComposerRules.swift so upstream merges do not conflict there.
extension SessionComposerRules {
    /// Any session that is not Happy Agent's can be stopped unless it says
    /// it can't (`capabilities.abort: false`). The desktop app's turns can't
    /// be stopped from here, and the CLI publishes capabilities only for
    /// Happy Agent, so the harness itself says so. Nil leaves Happy Agent to
    /// upstream's rule.
    static func addonsCanAbortAgent(_ metadata: JSONValue?) -> Bool? {
        if ClaudeDesktopHarness.isSession(metadata) { return false }
        guard RigCatalog.isRigV1(metadata) else {
            return metadata?["capabilities"]?["abort"]?.boolValue != false
        }
        return nil
    }

    /// The desktop's inbox hands Claude text only.
    static func addonsAcceptsAttachments(_ metadata: JSONValue?) -> Bool {
        !ClaudeDesktopHarness.isSession(metadata)
    }
}

extension ComposerChipSet {
    /// The desktop app owns its session's modes: no chip opens.
    static func addonsCanPick(_ metadata: JSONValue?) -> Bool {
        !ClaudeDesktopHarness.isSession(metadata)
    }

    /// The desktop session's model chip names the harness instead, as the
    /// new-session dock does.
    static func addonsModelName(_ metadata: JSONValue?) -> String? {
        ClaudeDesktopHarness.isSession(metadata) ? ClaudeDesktopHarness.name : nil
    }
}
