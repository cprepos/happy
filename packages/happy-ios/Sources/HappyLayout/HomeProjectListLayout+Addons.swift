import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Our addons' harness names on home's project and worktree rows, kept out of
// HomeProjectListLayout.swift so upstream merges do not conflict there.
// `ProjectCardLayout.Input.harness` is what runs the chat a tap opens (nil for
// a project with only worktrees); `WorktreeRowLayout.Input.harness` follows a
// worktree's name, which hugs its text then (`HomeRowHarnessLine`).

extension ProjectCardLayout.Input {
    /// Upstream's fields with the harness after the name.
    public init(width: CGFloat, hairline: CGFloat, name: Measurable, harness: Measurable?, showsDot: Bool, changes: Measurable?, showsAdd: Bool, showsTree: Bool) {
        self.init(width: width, hairline: hairline, name: name, showsDot: showsDot, changes: changes, showsAdd: showsAdd, showsTree: showsTree)
        self.harness = harness
    }
}

extension ProjectCardLayout {
    /// The row with the harness beside the name or under it
    /// (`ProjectRowText`); without one `init` lays out upstream's row.
    init(_ input: Input, harness: Measurable) {
        typealias M = ProjectListMetrics
        let width = max(0, input.width)
        var sizes: [CGSize] = []
        if input.showsDot { sizes.append(CGSize(width: M.dotSize, height: M.dotSize)) }
        let changesSize = input.changes?.size(fitting: .greatestFiniteMagnitude)
        if let changesSize { sizes.append(changesSize) }
        if input.showsAdd { sizes.append(M.addButton) }
        // Where the trailing column starts doesn't depend on the height.
        let trailingMinX = trailingFrames(sizes, right: width - M.paddingX, midY: 0, gap: M.trailingGap).minX
        let nameRight = sizes.isEmpty ? width - M.paddingX : trailingMinX - M.trailingMarginLeft
        let text = ProjectRowText(x: M.nameX, right: nameRight, rowRight: width - M.paddingX, name: input.name, harness: harness)
        let trailingHeight = sizes.map(\.height).max() ?? 0

        let height = text.rowHeight(designed: M.projectRowHeight, trailing: trailingHeight, changes: changesSize?.height ?? 0)
        let midY = height / 2
        let textMidY = text.midY(rowMidY: midY, trailing: trailingHeight)
        size = CGSize(width: width, height: height)
        avatar = CGRect(x: M.paddingX, y: midY - M.avatarSize / 2, width: M.avatarSize, height: M.avatarSize)
        let line = M.treeLineWidth(hairline: input.hairline)
        let stemTop = (height + M.avatarSize) / 2
        stem = input.showsTree
            ? CGRect(x: M.paddingX + (M.avatarSize - line) / 2, y: stemTop, width: line, height: height - stemTop)
            : nil
        var frames = trailingFrames(sizes, right: width - M.paddingX, midY: text.trailingMidY(midY: midY), gap: M.trailingGap).frames[...]
        dot = input.showsDot ? frames.popFirst() : nil
        changes = changesSize != nil ? frames.popFirst() : nil
        add = input.showsAdd ? frames.popFirst() : nil
        name = CGRect(x: M.nameX, y: text.nameY(midY: textMidY), width: text.lane, height: text.name.height)
        self.harness = text.harnessFrame(midY: textMidY)
    }
}

extension WorktreeRowLayout.Input {
    /// Upstream's fields with the harness after the worktree's name.
    public init(width: CGFloat, hairline: CGFloat, label: Measurable, chevron: CGSize? = nil, showsDot: Bool, changes: Measurable?, last: Bool, harness: HomeRowHarnessText?) {
        self.init(width: width, hairline: hairline, label: label, chevron: chevron, showsDot: showsDot, changes: changes, last: last)
        self.harness = harness
    }
}

extension WorktreeRowLayout {
    /// The harness after the name, `feature-x · OpenCode`: the name gives
    /// up width first. A row without one keeps upstream's frames.
    mutating func placeHarness(_ input: Input, labelX: CGFloat, midY: CGFloat, lane: CGFloat, text: CGFloat) {
        guard let harness = input.harness else { return }
        let harnessLine = HomeRowHarnessLine(harness, x: labelX, midY: midY, lane: lane, label: text)
        harnessSeparator = harnessLine.separator
        self.harness = harnessLine.harness
        label.size.width = harnessLine.labelWidth
    }
}
