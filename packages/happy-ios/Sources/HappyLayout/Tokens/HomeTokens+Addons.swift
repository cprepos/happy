import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Our home rows' harness name tokens, kept out of HomeTokens.swift so
// upstream merges do not conflict there.

extension TextStyles {
    /// FlatSessionRow's `harness`: the workspace's size and line, heavier.
    public static let sessionHarness = TextStyle(.semiBold, size: 13, lineHeight: 18)
}

/// `feature-x · OpenCode`: what parts a worktree's name from its harness.
public enum HomeRowHarness {
    public static let separator = "·"
    /// Either side of the separator: about a space of the line's text.
    public static let gap: CGFloat = 4
}
