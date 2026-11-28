import Foundation
import HappyWire

extension MachineActions {
    /// The machine's displays as its daemon detects them now (`screen-list`,
    /// happy-cli `addons/screens/publish.ts`): a list of `Screen`, read as
    /// leniently as the metadata's (`MachineScreens.parse(list:)`).
    public func screenList(machineId: String) async throws -> [Screen] {
        MachineScreens.parse(list: try await call(machineId: machineId, method: "screen-list", params: .object([:])))
    }
}
