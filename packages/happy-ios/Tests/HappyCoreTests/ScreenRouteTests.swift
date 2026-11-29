import XCTest
@testable import HappyCore
import HappyStore
import HappyWire

/// Which paired computers a machine's display is tried through
/// (`ScreenRoute`): a loopback display only through the machine's own
/// computer, the one whose instance id the CLI recorded in the machine's
/// metadata (`agentInstanceId`), never one named like its host or display
/// name; a LAN display through the one that worked last, then the
/// machine's own, then every other paired computer.
final class ScreenRouteTests: XCTestCase {
    private typealias Fixture = LegacyHomeFixtures

    private let airID = "airairairairairairairair"
    private let mlID = "xu3gmj87p4goav2ubm6sw1m2"
    private lazy var air = LegacyLinkComputer(id: "direct-air", name: AgentName.friendly("prep-air"), instanceId: airID)
    private lazy var ml = LegacyLinkComputer(id: "direct-ml", name: AgentName.friendly("prep-ml"), instanceId: mlID)
    private let pro = LegacyLinkComputer(id: "direct-pro", name: AgentName.friendly("prep-pro"))

    private let loopback = Screen(id: "display-1", name: "Display 1", index: 1, primary: true, host: "127.0.0.1", port: 5900, auth: .vnc)
    private let lan = Screen(id: "display-1", name: "Display 1", index: 1, primary: true, host: "192.168.2.20", port: 5900, auth: .vnc)

    /// prep-air's machine, as the CLI records it: its MAC as its host, and
    /// (unless `agent` is nil) its agent's instance id.
    private func machine(agent: String?, host: String = "20:7B:D2:E0:17:37", displayName: String = "prep-air") -> MachineRecord {
        var machine = Fixture.machine("m-air", active: true, name: displayName)
        var fields: [String: JSONValue] = ["displayName": .string(displayName), "host": .string(host)]
        if let agent { fields["agentInstanceId"] = .string(agent) }
        machine.metadata = .object(fields)
        return machine
    }

    func testTheScreensAreLoopbackAndLAN() {
        XCTAssertTrue(loopback.isLoopback)
        XCTAssertFalse(lan.isLoopback)
    }

    // MARK: Loopback

    func testALoopbackDisplayGoesOnlyThroughTheMachinesOwnComputer() {
        let ids = ScreenRoute.candidates(machine: machine(agent: airID), screen: loopback, computers: [ml, pro, air], remembered: "direct-ml")
        XCTAssertEqual(ids, ["direct-air"])
    }

    func testALoopbackDisplayWithNoRecordedComputerHasNoRoute() {
        // A computer named exactly like the machine's host or display name
        // is never its own.
        let named = LegacyLinkComputer(id: "named-air", name: "prep-air")
        let mac = LegacyLinkComputer(id: "named-mac", name: "20:7B:D2:E0:17:37")
        let friendly = LegacyLinkComputer(id: "named-friendly", name: AgentName.friendly("prep-air"))
        let computers = [named, mac, friendly, ml]
        XCTAssertEqual(ScreenRoute.candidates(machine: machine(agent: nil), screen: loopback, computers: computers, remembered: nil), [])
        XCTAssertEqual(ScreenRoute.candidates(machine: machine(agent: nil, host: "prep-air"), screen: loopback, computers: computers, remembered: "named-air"), [])
        XCTAssertEqual(ScreenRoute.candidates(machine: nil, screen: loopback, computers: computers, remembered: nil), [])
    }

    func testALoopbackDisplayWhoseRecordedComputerIsNotPairedHasNoRoute() {
        let named = LegacyLinkComputer(id: "named-air", name: "prep-air")
        XCTAssertEqual(ScreenRoute.candidates(machine: machine(agent: airID), screen: loopback, computers: [named, ml, pro], remembered: nil), [])
        // A malformed recorded id is none.
        XCTAssertEqual(ScreenRoute.candidates(machine: machine(agent: "NOPE"), screen: loopback, computers: [air, ml], remembered: nil), [])
        // Two computers with the machine's id: neither is certain.
        let twin = LegacyLinkComputer(id: "twin", name: "Studio", instanceId: airID)
        XCTAssertEqual(ScreenRoute.candidates(machine: machine(agent: airID), screen: loopback, computers: [air, twin], remembered: nil), [])
    }

    // MARK: LAN

    func testALANDisplayGoesThroughTheRememberedThenTheOwnThenTheRest() {
        let ids = ScreenRoute.candidates(machine: machine(agent: airID), screen: lan, computers: [pro, ml, air], remembered: "direct-ml")
        XCTAssertEqual(ids, ["direct-ml", "direct-air", "direct-pro"])
        // The remembered one is the machine's own: once.
        XCTAssertEqual(ScreenRoute.candidates(machine: machine(agent: airID), screen: lan, computers: [pro, ml, air], remembered: "direct-air"),
                       ["direct-air", "direct-pro", "direct-ml"])
    }

    func testALANDisplayDropsARememberedComputerNoLongerPaired() {
        XCTAssertEqual(ScreenRoute.candidates(machine: machine(agent: airID), screen: lan, computers: [pro, ml, air], remembered: "gone"),
                       ["direct-air", "direct-pro", "direct-ml"])
    }

    func testALANDisplayWithNoRecordedComputerTriesEveryPairedOneInOrder() {
        let named = LegacyLinkComputer(id: "named-air", name: "prep-air")
        // The one named like the host is not moved ahead: no computer is own.
        XCTAssertEqual(ScreenRoute.candidates(machine: machine(agent: nil, host: "prep-air"), screen: lan, computers: [pro, ml, named], remembered: nil),
                       ["direct-pro", "direct-ml", "named-air"])
        XCTAssertEqual(ScreenRoute.candidates(machine: nil, screen: lan, computers: [pro, ml], remembered: "direct-ml"), ["direct-ml", "direct-pro"])
    }
}
