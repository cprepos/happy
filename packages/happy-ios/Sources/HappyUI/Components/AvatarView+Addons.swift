#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

/// The desktop app's badge on an avatar: its display, on a plate of the
/// badge's colour that cuts it out of Claude's mark
/// (`AvatarBadge.desktopBadge`). `AvatarView` holds one in its one marked
/// field, so the views stay out of AvatarView.swift.
@MainActor
final class AvatarDesktopBadge {
    let plate = UIView()
    let display = UIImageView(image: UIImage(
        systemName: "desktopcomputer",
        withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)
    ))

    init() {
        plate.backgroundColor = UIColor(Palette.surface)
        plate.isHidden = true
        display.contentMode = .scaleAspectFit
        display.tintColor = UIColor(Palette.text)
    }

    /// Above the badge's glyph, hidden until a desktop session's badge
    /// is laid out.
    func install(in badge: UIView) {
        badge.addSubview(plate)
        plate.addSubview(display)
    }

    /// After the badge's own layout: the desktop app's mark in place of
    /// Claude's, and the display beside it when the badge is big enough.
    func layout(_ harness: SessionAvatar.Harness, circle side: CGFloat, glyph: UIImageView) {
        plate.isHidden = true
        guard harness == .claudeDesktop else { return }
        let desktop = AvatarBadge.desktopBadge(circle: side)
        glyph.setLayoutFrame(desktop.mark)
        guard let frame = desktop.plate, let shown = desktop.display else { return }
        plate.isHidden = false
        plate.setLayoutFrame(frame)
        plate.layer.cornerRadius = frame.width / 2
        display.setLayoutFrame(shown.offsetBy(dx: -frame.minX, dy: -frame.minY))
    }
}
#endif
