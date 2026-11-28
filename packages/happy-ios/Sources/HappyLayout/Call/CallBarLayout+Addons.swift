import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

extension CallBarLayout {
    /// The relay voice's options button (`CallBarView+Addons.swift`): its
    /// touch box just after mute's, as tall as mute's, and its glyph on
    /// mute's line, centred in the box.
    public var options: CGRect {
        CGRect(x: mute.maxX, y: mute.minY, width: Metrics.button, height: mute.height)
    }

    public var optionsGlyph: CGRect {
        CGRect(x: (options.midX - Metrics.glyph / 2).rounded(.down), y: muteGlyph.minY,
               width: Metrics.glyph, height: Metrics.glyph)
    }
}
