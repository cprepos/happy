#if canImport(UIKit)
import Foundation
import ObjectiveC
import UIKit

// Ours (addons): a second picture of the same connection, for the desktop
// mini player in the chat, kept out of LiveBrowserVNCController.swift so
// upstream merges don't conflict there. The controller only calls in, with
// each frame it draws and each status it shows. With no `mirror` and no
// `mirrorStatus` (the browser, the full-screen desktop) only the last frame
// and status are kept.

extension LiveBrowserVNCController {
    private static var mirrorKey: UInt8 = 0

    /// What the mirror holds: who hears, and what they last heard.
    private final class MirrorBox {
        var frame: ((VNCImage) -> Void)?
        var status: ((String?, Bool) -> Void)?
        var image: VNCImage?
        var shown: (text: String?, busy: Bool)?
    }

    private var mirrorState: MirrorBox {
        if let state = objc_getAssociatedObject(self, &Self.mirrorKey) as? MirrorBox { return state }
        let state = MirrorBox()
        objc_setAssociatedObject(self, &Self.mirrorKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }

    /// Each frame as the screen draws it. Set, it hears the last frame at
    /// once, if there is one.
    var mirror: ((VNCImage) -> Void)? {
        get { mirrorState.frame }
        set {
            mirrorState.frame = newValue
            if let newValue, let image = mirrorState.image { newValue(image) }
        }
    }

    /// Each status as the status box shows it: its text (nil, none) and
    /// whether the spinner turns. Set, it hears the last one at once.
    var mirrorStatus: ((String?, Bool) -> Void)? {
        get { mirrorState.status }
        set {
            mirrorState.status = newValue
            if let newValue, let shown = mirrorState.shown { newValue(shown.text, shown.busy) }
        }
    }

    /// The last frame drawn.
    var mirrorImage: VNCImage? { mirrorState.image }

    /// The controller drew `image`.
    func mirrorFrame(_ image: VNCImage) {
        let state = mirrorState
        state.image = image
        state.frame?(image)
    }

    /// The controller's status box now says `text` (nil, hidden).
    func mirrorShow(status text: String?, busy: Bool) {
        let state = mirrorState
        state.shown = (text, busy)
        state.status?(text, busy)
    }
}
#endif
