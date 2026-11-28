import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Our addons' location row for `FlatSessionRowLayout`: the harness's name and
// the computer's on the workspace's row, kept out of SessionListLayout.swift
// so upstream merges do not conflict there.
//
//     |                    | workspace · harness ⑂ …… ✎ |8| ≈ +12 -3 |16|
//
// Beside a worktree the harness's name follows it, `feature-x · OpenCode`,
// whole while the worktree truncates (`HomeRowHarnessLine`). With no worktree,
// or grouped by host, it is its own text at the start of that row instead
// (`leadingHarness`), keeping its width while what follows truncates; it is
// one of the workspace's line (same size and line height), so a row with one
// holds a line even without a workspace. An account on more than one computer
// has the computer's name on that row too (`host`), behind a 13
// `desktop-outline`; that name and the workspace share what the harness
// leaves, in proportion to their widths (`flexShrink: 1` on both).
//
// The fields: `Input.leadingHarness` is the harness as its own text at the
// head of the row (a chat with no worktree to say it after, and a chat grouped
// by host); it beats `Input.harness`, the harness after the workspace. `host`
// is nil unless the account's chats span more than one computer
// (`SessionRow.hostName`). On the layout, `harnessSeparator` is the dot ahead
// of a harness after the worktree (a harness of its own has none) and
// `harness` its name wherever the row has it.

extension FlatSessionRowLayout.Input {
    /// Whether a harness or a computer holds the workspace's line up, as a
    /// workspace does. Its glyph (13.33 at most) never reaches the row's 18,
    /// so a harness alone is as tall as its line.
    var holdsLocationLine: Bool { leadingHarness != nil || host != nil }

    /// Upstream's fields, then a harness of its own at the head of the row.
    public init(
        width: CGFloat,
        title: Measurable,
        timestamp: Measurable,
        project: Measurable,
        workspace: Measurable?,
        leadingHarness: Measurable?,
        host: Measurable? = nil,
        branchIcon: CGSize = CGSize(width: FlatSessionRowLayout.Metrics.branchIconSize, height: FlatSessionRowLayout.Metrics.branchIconSize),
        changes: CGSize? = nil,
        draftIcon: CGSize? = nil,
        showsDivider: Bool,
        lines: FlatSessionRowLayout.Lines = .designed,
        avatarSize: CGFloat = FlatSessionRowLayout.Metrics.avatarSize,
        harness: HomeRowHarnessText? = nil
    ) {
        self.init(
            width: width, title: title, timestamp: timestamp, project: project, workspace: workspace,
            branchIcon: branchIcon, changes: changes, draftIcon: draftIcon, showsDivider: showsDivider,
            lines: lines, avatarSize: avatarSize
        )
        self.leadingHarness = leadingHarness
        self.host = host
        self.harness = harness
    }

    /// Upstream's fields, then the computer's name.
    public init(
        width: CGFloat,
        title: Measurable,
        timestamp: Measurable,
        project: Measurable,
        workspace: Measurable?,
        host: Measurable?,
        branchIcon: CGSize = CGSize(width: FlatSessionRowLayout.Metrics.branchIconSize, height: FlatSessionRowLayout.Metrics.branchIconSize),
        changes: CGSize? = nil,
        draftIcon: CGSize? = nil,
        showsDivider: Bool,
        lines: FlatSessionRowLayout.Lines = .designed,
        avatarSize: CGFloat = FlatSessionRowLayout.Metrics.avatarSize,
        harness: HomeRowHarnessText? = nil
    ) {
        self.init(
            width: width, title: title, timestamp: timestamp, project: project, workspace: workspace,
            branchIcon: branchIcon, changes: changes, draftIcon: draftIcon, showsDivider: showsDivider,
            lines: lines, avatarSize: avatarSize
        )
        self.host = host
        self.harness = harness
    }

    /// Upstream's fields, then the harness after the workspace.
    public init(
        width: CGFloat,
        title: Measurable,
        timestamp: Measurable,
        project: Measurable,
        workspace: Measurable?,
        branchIcon: CGSize = CGSize(width: FlatSessionRowLayout.Metrics.branchIconSize, height: FlatSessionRowLayout.Metrics.branchIconSize),
        changes: CGSize? = nil,
        draftIcon: CGSize? = nil,
        showsDivider: Bool,
        lines: FlatSessionRowLayout.Lines = .designed,
        avatarSize: CGFloat = FlatSessionRowLayout.Metrics.avatarSize,
        harness: HomeRowHarnessText?
    ) {
        self.init(
            width: width, title: title, timestamp: timestamp, project: project, workspace: workspace,
            branchIcon: branchIcon, changes: changes, draftIcon: draftIcon, showsDivider: showsDivider,
            lines: lines, avatarSize: avatarSize
        )
        self.harness = harness
    }
}

extension FlatSessionRowLayout {
    /// The row's height with a harness of its own and maybe a computer on
    /// the workspace's line: what `init` makes `size.height` for them.
    public static func height(
        lines: Lines,
        workspace: Bool,
        harness: Bool,
        host: Bool = false,
        changes: Bool = false,
        branchIcon: CGFloat = Metrics.branchIconSize,
        draftIcon: CGFloat = 0,
        avatarSize: CGFloat = Metrics.avatarSize
    ) -> CGFloat {
        height(lines: lines, workspace: workspace || harness || host, changes: changes, branchIcon: branchIcon, draftIcon: draftIcon, avatarSize: avatarSize)
    }

    /// The row's height with a computer on the workspace's line.
    public static func height(
        lines: Lines,
        workspace: Bool,
        host: Bool,
        changes: Bool = false,
        branchIcon: CGFloat = Metrics.branchIconSize,
        draftIcon: CGFloat = 0,
        avatarSize: CGFloat = Metrics.avatarSize
    ) -> CGFloat {
        height(lines: lines, workspace: workspace || host, changes: changes, branchIcon: branchIcon, draftIcon: draftIcon, avatarSize: avatarSize)
    }

    /// Lays the workspace's row out again with the harness and the computer
    /// on it, once `init` has placed upstream's workspace and glyph. A row
    /// with neither keeps upstream's frames.
    mutating func placeLocation(_ input: Input, x: CGFloat, y workspaceY: CGFloat, rowHeight workspaceRowHeight: CGFloat, width locationWidth: CGFloat) {
        typealias M = Metrics
        let hasWorkspace = input.workspace != nil
        let hasHarness = input.leadingHarness != nil
        // Only ever one of the two, and this one only beside a worktree.
        let lineHarness = hasHarness || !hasWorkspace ? nil : input.harness
        let hasHost = input.host != nil
        guard hasHarness || hasHost || lineHarness != nil else { return }
        // The harness keeps its width (`flexShrink: 0`), only ever held to
        // the row; the workspace has what it leaves.
        var cursor = x
        if let harness = input.leadingHarness {
            let textSize = harness.size(fitting: locationWidth)
            self.harness = CGRect(x: x, y: workspaceY + (workspaceRowHeight - textSize.height) / 2, width: textSize.width, height: textSize.height)
            cursor += textSize.width
        } else {
            self.harness = nil
        }
        // What follows, every piece 4 from the last: the computer's glyph
        // and name, the workspace's name and glyph. Too wide together, the
        // two names give up width in proportion to their own.
        let icon = input.branchIcon
        let gap = M.workspaceIconGap
        let pieces = (hasHarness ? 1 : 0) + (hasHost ? 2 : 0) + (hasWorkspace ? 2 : 0)
        let icons = (hasHost ? icon.width : 0) + (hasWorkspace ? icon.width : 0)
        let room = max(0, locationWidth - (cursor - x) - icons - CGFloat(max(0, pieces - 1)) * gap)
        var hostRoom = room
        var workspaceRoom = room
        if let host = input.host, let workspace = input.workspace {
            let hostWidth = host.size(fitting: .greatestFiniteMagnitude).width
            let workspaceWidth = workspace.size(fitting: .greatestFiniteMagnitude).width
            let wanted = hostWidth + workspaceWidth
            // A harness after the workspace keeps its width too.
            let shared = max(0, room - (lineHarness.map { HomeRowHarnessLine.tail($0, lane: room) } ?? 0))
            if wanted > shared {
                hostRoom = shared * hostWidth / wanted
                workspaceRoom = shared * workspaceWidth / wanted
            }
        }
        if hasHarness, hasHost || hasWorkspace { cursor += gap }
        if let host = input.host {
            hostIcon = CGRect(x: cursor, y: workspaceY + (workspaceRowHeight - icon.height) / 2, width: icon.width, height: icon.height)
            cursor += icon.width + gap
            let textSize = host.size(fitting: hostRoom)
            self.host = CGRect(x: cursor, y: workspaceY + (workspaceRowHeight - textSize.height) / 2, width: textSize.width, height: textSize.height)
            cursor += textSize.width
            if hasWorkspace { cursor += gap }
        } else {
            hostIcon = nil
            self.host = nil
        }
        if let workspace = input.workspace {
            let textSize = workspace.size(fitting: workspaceRoom)
            let harnessLine = lineHarness.map {
                HomeRowHarnessLine($0, x: cursor, midY: workspaceY + workspaceRowHeight / 2, lane: max(0, x + locationWidth - cursor - gap - icon.width), label: textSize.width)
            }
            harnessSeparator = harnessLine?.separator
            if let harnessLine { self.harness = harnessLine.harness }
            let textWidth = harnessLine?.labelWidth ?? textSize.width
            self.workspace = CGRect(
                x: cursor,
                y: workspaceY + (workspaceRowHeight - textSize.height) / 2,
                width: textWidth,
                height: textSize.height
            )
            branchIcon = CGRect(
                x: (harnessLine?.harness.maxX ?? cursor + textWidth) + M.workspaceIconGap,
                y: workspaceY + (workspaceRowHeight - icon.height) / 2,
                width: icon.width,
                height: icon.height
            )
        } else {
            self.workspace = nil
            branchIcon = nil
        }
    }
}
