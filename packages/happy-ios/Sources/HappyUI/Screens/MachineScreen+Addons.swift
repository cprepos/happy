#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

/// Our additions to `MachineViewController` (more harnesses in the CLI
/// group), kept out of its file so
/// upstream merges don't conflict there.
extension MachineViewController {
    /// Claude Desktop after Claude, and OpenCode after OpenClaw, when the
    /// daemon reported them. `rows` starts as upstream's four.
    func addAddonHarnesses(to rows: inout [ItemRowView], _ cli: MachineDetailsModel.CLIAvailability, row: (String, Bool) -> ItemRowView) {
        if let desktop = cli.claudeDesktop { rows.insert(row(Strings.Harnesses.claudeDesktop, desktop), at: 1) }
        if let opencode = cli.opencode { rows.append(row(Strings.Harnesses.opencode, opencode)) }
    }

    /// Upstream's hook for our links row. There is none any more: a chat's
    /// links open through the computer it runs on, never a picked one, so
    /// there is no pick to show or forget.
    func linksGroup() -> ItemGroupView? { nil }
}
#endif
