import Foundation
import HappyStore

/// Which paired computers a machine's display is tried through, in order.
/// The phone never dials a VNC server itself: the bytes go through a paired
/// computer's workspace proxy (happy-agent), never ssh and never the
/// machine's own daemon.
///
/// A display on the machine's own loopback is reachable only from the
/// paired computer that is that machine: the one whose `instanceId` is
/// the `agentInstanceId` the CLI recorded in the machine's metadata
/// (`LegacyLinkRoute.agentInstance(machine:)`), never one named like its
/// host or display name; with none, or two with that id, there is no
/// route. A display at a LAN address is reachable from any paired
/// computer on that LAN (a Mac or prep-max through prep-ml's proxy), so
/// the one that worked last comes first, then the machine's own, then
/// every other paired computer. A proxy that doesn't carry the address
/// refuses (403 `destination_not_allowed`), and the next one is tried.
public enum ScreenRoute {
    public static func candidates(machine: MachineRecord?, screen: Screen, computers: [LegacyLinkComputer], remembered: String?) -> [String] {
        let own: String? = LegacyLinkRoute.agentInstance(machine: machine).flatMap { LegacyLinkRoute.only($0, among: computers) }?.id
        if screen.isLoopback { return own.map { [$0] } ?? [] }
        var ordered: [String] = []
        let known = Set(computers.map(\.id))
        for id in [remembered, own].compactMap({ $0 }) + computers.map(\.id) where known.contains(id) && !ordered.contains(id) {
            ordered.append(id)
        }
        return ordered
    }

    /// The paired computer a machine's displays opened through last: not a
    /// secret, so plain defaults.
    public static func remembered(machineId: String, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key(machineId))
    }

    public static func remember(_ computerId: String, machineId: String, defaults: UserDefaults = .standard) {
        defaults.set(computerId, forKey: key(machineId))
    }

    static func key(_ machineId: String) -> String { "desktopRoute.\(machineId)" }
}
