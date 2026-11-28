import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Our additions to `LegacyChatScreenLayout`, kept out of the upstream file
// so upstream merges don't conflict there; the upstream file keeps the
// stored fields (an extension can't add them) and one call per site.
//
// The red live-browser line stands on the composer's card, its dot on the
// card's right edge, as on an agent's chat (`ChatStatusLineLayout`).
// `Input.composerCard` is that card in the composer's coordinates (nil: no
// line), `Input.browser` the line's measured text (nil while hidden). Where
// the composer keeps no room above its card for the line, the dock grows by
// what it lacks; `browser` is where the line goes, in the dock.

extension LegacyChatScreenLayout {
    /// How far the composer moves down so the line fits above its card: 0
    /// with no line, or with room enough.
    static func liveBrowserLift(_ input: Input) -> CGFloat {
        guard let card = input.composerCard, let lineHeight = ChatStatusLineLayout.height(voice: nil, browser: input.browser) else { return 0 }
        return max(0, lineHeight - card.minY)
    }

    /// The line's row, standing on the card of the composer at `composer`.
    static func liveBrowserRow(_ input: Input, composer: CGRect) -> ChatStatusLineLayout.Row? {
        input.composerCard.flatMap { card in
            ChatStatusLineLayout(above: card.offsetBy(dx: composer.minX, dy: composer.minY), voice: nil, browser: input.browser)?.browser
        }
    }
}
