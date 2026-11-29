#if canImport(UIKit)
import Foundation

// Ours (addons): the desktop viewer's words. English only for now, kept
// next to the viewer and out of Strings/, so the translation catalogs and
// their counts don't change until the viewer's words settle.

extension Strings {
    enum Desktop {
        static let viewDesktop = "View desktop"
        static let group = "Desktop"
        static func displays(_ count: Int) -> String { "\(count) displays" }
        static let done = "Done"
        static let displaySwitcher = "Displays"
        static let wholeDesktop = "Whole desktop"
        static let takeControl = "Take control"
        static let viewOnly = "View only"
        static let controlOn = "You have control"
        static let controlOff = "View only: taps and keys aren’t sent"
        static let takeControlHint = "Tap Take control to use the keyboard and mouse"
        static let forgetPassword = "Forget password"
        static let forgotten = "Password forgotten"
        static let reconnect = "Reconnect"
        static let minimize = "Minimize"
        static let disconnect = "Disconnect"
        static let paused = "Paused"
        static let showDesktop = "Show desktop"
        static let miniPlayer = "Desktop mini player"

        static let connecting = "Connecting to the desktop…"
        static let reconnecting = "Connection lost — reconnecting…"
        static let failed = "Couldn’t reach the desktop."
        static let wrongPassword = "The desktop refused the password."
        static let unreachable = "No paired computer can reach this desktop."
        static let noComputer = "Pair the computer, or one on its network, to view its desktop."
        static let unsupportedSecurity = "The desktop’s VNC server asks for a login this app doesn’t support yet. Turn on “VNC viewers may control screen with password”."

        static let passwordTitle = "VNC password"
        static func passwordMessage(_ name: String) -> String { "The password for screen sharing on \(name). It is kept in this iPhone’s Keychain." }
        static let passwordWrongTitle = "Wrong password"
        static let passwordPlaceholder = "Password"
        static let connect = "Connect"
        static let cancel = "Cancel"
        static let ardTitle = "Can’t open this desktop yet"
        static let ardMessage = "It accepts only a Mac account login (Apple Remote Desktop). Turn on “VNC viewers may control screen with password” in Screen Sharing’s settings."
        static let ok = "OK"
    }
}
#endif
