#if canImport(UIKit)
import HappyCore
import UIKit

// Our addition to `ChatPlanView`, kept out of `ChatPlanView.swift` so
// upstream merges don't conflict there: the live browsers' chips, which
// the plan view keeps in this one pool.

/// The live-browser chips a plan view shows (`LiveBrowserChipView`), reused
/// in order as its other embeds are.
@MainActor
final class LiveBrowserChipPool {
    private(set) var views: [LiveBrowserChipView] = []
    private var index = 0

    /// A plan is placed from the first chip again.
    func begin() { index = 0 }

    /// The next chip, made and added to `host` if there is none to reuse,
    /// placed at `frame` showing `link`.
    func place(_ link: LiveBrowserLink, frame: CGRect, in host: UIView) -> UIView {
        if index == views.count {
            let view = LiveBrowserChipView()
            views.append(view)
            host.addSubview(view)
        }
        let view = views[index]
        index += 1
        view.setLayoutFrame(frame)
        view.apply(link)
        return view
    }

    /// The chips this plan didn't place: emptied and hidden.
    func hideRest() {
        for view in views[index...] {
            view.apply(nil)
            view.isHidden = true
        }
    }
}
#endif
