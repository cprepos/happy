import Foundation
import HappyWire

// Our Manual answer to a plan, and plain "Yes" on a plan landing on `auto`,
// kept out of ChatPermissionButtons.swift so upstream merges do not
// conflict there.
extension ChatPermissionButtons {
    /// "Yes, but ask me about every change" after "Yes, allow everything",
    /// on a plan only. `default` marks it answered only on a plan, the one
    /// place it exists; every other tool's plain "Yes" sends no mode at all.
    /// Answered this way, upstream's plain "Yes" would read as the one used,
    /// so it is unmarked here.
    static func addonsAddManual(to buttons: inout [PermissionButton], toolName: String, approved: Bool, denied: Bool, mode: String?) {
        guard planNames.contains(toolName), let everything = buttons.firstIndex(where: { $0.kind == .allowEverything }) else { return }
        let manual = approved && mode == "default"
        if manual, let allow = buttons.firstIndex(where: { $0.kind == .allow }) {
            buttons[allow].selected = false
            buttons[allow].inactive = true
        }
        let other = buttons.contains { $0.selected }
        buttons.insert(PermissionButton(kind: .allowManual, selected: manual, inactive: denied || other, maxLines: 2), at: everything + 1)
    }

    /// Approving a plan is the moment the session leaves plan mode, so the
    /// answer names the mode it lands in. Plain "Yes" lands on `auto`: saying
    /// yes to a plan means "go do it", while `default` stops for every tool
    /// call and reads as the approval not having taken; people who want that
    /// press `allowManual` instead. A CLI too old to parse `auto` would drop
    /// the mode and leave the session in plan mode, so it keeps `default`.
    /// Nil for every other tool: upstream's answer.
    static func addonsPlanAllow(toolName: String, cliVersion: String?) -> PermissionReply? {
        guard planNames.contains(toolName) else { return nil }
        let mode = AgentDefaults.permissionModeSupportedByCli("auto", cliVersion: cliVersion) ? "auto" : "default"
        return PermissionReply(allow: true, mode: mode, permissionMode: mode)
    }

    static var addonsManualReply: PermissionReply {
        PermissionReply(allow: true, mode: "default", permissionMode: "default")
    }
}
