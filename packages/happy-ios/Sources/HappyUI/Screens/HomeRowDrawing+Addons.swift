#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

/// Addons to Home's row drawing: a chat's location row (its harness, the
/// computer it runs on and its worktree), and a project's or worktree's
/// harness name. HomeRowDrawing calls these from single marked lines.
extension HomeRowDrawing {
    /// A chat's harness sits after the worktree on its line, `feature-x · OpenCode`.
    /// A chat with no worktree, or grouped by host, has it as its own text at the head.
    nonisolated static func harnessOnWorktreeLine(_ row: SessionRow, groupedByHost: Bool) -> Bool {
        !groupedByHost && row.workspaceName != nil
    }

    /// The flat row's input with the location row's harness and host added.
    nonisolated static func located(_ input: FlatSessionRowLayout.Input, _ row: SessionRow, groupedByHost: Bool, measured: (String, TextStyle) -> Measurable) -> FlatSessionRowLayout.Input {
        var input = input
        let onWorktreeLine = harnessOnWorktreeLine(row, groupedByHost: groupedByHost)
        input.leadingHarness = onWorktreeLine ? nil : row.harnessName.map { measured($0, TextStyles.sessionHarness) }
        input.host = row.hostName.map { measured($0, TextStyles.sessionWorkspace) }
        input.harness = onWorktreeLine ? harnessText(row.harnessName, TextStyles.sessionWorkspace, measured: measured) : nil
        return input
    }

    /// The located row's spoken label, its place in the order it is drawn;
    /// nil when the row has no harness or host, so upstream's label stands.
    nonisolated static func locatedAccessibilityLabel(_ row: SessionRow, name: String, groupedByHost: Bool, catalog: TranslationCatalog) -> String? {
        guard row.harnessName != nil || row.hostName != nil else { return nil }
        let status = row.state == .permissionRequired ? catalog("status.permissionRequired") : row.state == .inputRequired ? catalog("status.inputRequired") : row.corner != .timestamp ? catalog("status.unread") : nil
        let place = harnessOnWorktreeLine(row, groupedByHost: groupedByHost) ? [row.hostName, row.workspaceName, row.harnessName] : [row.harnessName, row.hostName, row.workspaceName]
        return ([name, status, row.projectName] + place + [row.timestamp]).compactMap { $0 }.joined(separator: ", ")
    }

    /// The location row's marks; nil when the row has no harness or host, so
    /// upstream draws the worktree alone.
    nonisolated static func locationMarks(_ row: SessionRow, _ layout: FlatSessionRowLayout, groupedByHost: Bool) -> [Mark]? {
        guard row.harnessName != nil || row.hostName != nil else { return nil }
        let onWorktreeLine = harnessOnWorktreeLine(row, groupedByHost: groupedByHost)
        var marks: [Mark] = []
        if !onWorktreeLine, let name = row.harnessName, let frame = layout.harness { marks.append(.text(name, TextStyles.sessionHarness, Palette.textSecondary, frame)) }
        if let frame = layout.hostIcon { marks.append(.icon("desktop-outline", 13, Palette.textSecondary, frame)) }
        // A name with no room left is not drawn: at width 0 text isn't held to its frame.
        if let name = row.hostName, let frame = layout.host, frame.width > 0 || layout.harness == nil { marks.append(.text(name, TextStyles.sessionWorkspace, Palette.textSecondary, frame)) }
        if let name = row.workspaceName, let frame = layout.workspace, frame.width > 0 || layout.harness == nil { marks.append(.text(name, TextStyles.sessionWorkspace, Palette.textSecondary, frame)) }
        if onWorktreeLine, let name = row.harnessName { marks += harnessMarks(name, TextStyles.sessionWorkspace, Palette.textSecondary, separator: layout.harnessSeparator, frame: layout.harness) }
        return marks
    }

    /// A harness name and its separator, measured in `style`.
    nonisolated static func harnessText(_ name: String?, _ style: TextStyle, measured: (String, TextStyle) -> Measurable) -> HomeRowHarnessText? {
        name.map { HomeRowHarnessText(name: measured($0, style), separator: measured(HomeRowHarness.separator, style)) }
    }

    /// The separator and harness name after a line's label.
    nonisolated static func harnessMarks(_ name: String, _ style: TextStyle, _ color: ColorToken, separator: CGRect?, frame: CGRect?) -> [Mark] {
        var marks: [Mark] = []
        if let separator { marks.append(.text(HomeRowHarness.separator, style, color, separator)) }
        if let frame, frame.width > 0 { marks.append(.text(name, style, color, frame)) }
        return marks
    }
}
#endif
