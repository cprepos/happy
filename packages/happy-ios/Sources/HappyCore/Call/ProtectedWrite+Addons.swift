import Foundation

// Addons: a private file (call history, a connection's private folder) is
// written with complete file protection. macOS refuses that option outright
// (EPERM, for a SwiftPM test and for the app run "Designed for iPad" on a
// Mac), and the `try?` around the write then dropped the file: the history
// was never kept there. Where the platform has no data protection to give,
// the file is written without it; on iOS a refused protected write is never
// retried unprotected.
extension Data {
    func addonsWriteProtected(to url: URL) {
        #if canImport(Darwin)
        do {
            try write(to: url, options: [.atomic, .completeFileProtection])
            return
        } catch {
            guard Self.addonsNoFileProtection else { return }
        }
        #endif
        try? write(to: url, options: .atomic)
    }

    /// The platform offers no data protection: macOS, or an iOS app on a Mac.
    static var addonsNoFileProtection: Bool {
        #if os(macOS) || targetEnvironment(macCatalyst)
        return true
        #else
        return ProcessInfo.processInfo.isiOSAppOnMac
        #endif
    }
}
