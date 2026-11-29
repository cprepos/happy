import XCTest
@testable import HappyCore
import HappyStore
import HappyWire

/// Which paired computer a Happy CLI chat's links open through
/// (docs/browser-proxy.addons.md, Routing): the chat's owner, else the box
/// its browser was created on, by its instance id, else the chat's own
/// computer, by the `agentInstanceId` the CLI recorded. Never by a host
/// name or a display name, never a picker, never a pick kept from before.
final class LegacyLinkRouteTests: XCTestCase {
    private typealias Fixture = LegacyHomeFixtures

    private let proID = "proproproproproproproprp"
    private let mlID = "xu3gmj87p4goav2ubm6sw1m2"
    private lazy var pro = LegacyLinkComputer(id: "direct-pro", name: AgentName.friendly("prep-pro"), instanceId: proID)
    private let air = LegacyLinkComputer(id: "direct-air", name: AgentName.friendly("prep-air"))
    private lazy var ml = LegacyLinkComputer(id: "direct-ml", name: AgentName.friendly("prep-ml"), instanceId: mlID)

    private func route(owner: String? = nil, _ box: LiveBrowserBox?, agent: String? = nil, _ computers: [LegacyLinkComputer], hosts: [String: Bool]? = nil) -> LegacyLinkRoute {
        LegacyLinkRoute.resolve(owner: owner, box: box, chatAgent: agent, computers: computers, hostWorkspaces: hosts)
    }

    // MARK: The chat's own computer

    /// The prep-ml media manager case: an agent's own chat (a bot's mirror)
    /// goes through that agent's connection, whatever else is paired, the
    /// chat recorded, or was picked before.
    func testAnAgentConnectionsChatRoutesThroughItsOwnConnection() {
        let storage = InMemoryKeyValueStore()
        storage.set(#"{"m1":"direct-pro"}"#, forKey: "relayLinkComputers")
        _ = LocalSettings(storage: storage)
        XCTAssertEqual(route(owner: "direct-ml", nil, agent: proID, [pro, air, ml]), .computer("direct-ml"))
        // Even against a box naming another computer.
        XCTAssertEqual(route(owner: "direct-ml", LiveBrowserBox(instanceId: proID, host: "prep-pro"), [pro, air, ml]), .computer("direct-ml"))
        // An owner no longer paired: the box decides, never a question.
        XCTAssertEqual(route(owner: "gone", LiveBrowserBox(instanceId: mlID, host: nil), [pro, ml]), .computer("direct-ml"))
    }

    func testTheOwnerIsTheOneConnectionThatHasTheBot() async {
        let bot = "mediamanagerbot"
        let clients: [(id: String, client: AgentClient)] = [
            ("direct-pro", AgentClient(transport: Bots([]), token: "t")),
            ("direct-ml", AgentClient(transport: Bots([bot]), token: "t")),
            ("direct-air", AgentClient(transport: Bots([]), token: "t")),
        ]
        let owner = await LegacyBrowserOwner.find(bot: bot, among: clients)
        XCTAssertEqual(owner, "direct-ml")
        let none = await LegacyBrowserOwner.find(bot: "otherbot", among: clients)
        XCTAssertNil(none)
        // Two that both have it: neither is certain.
        let twins: [(id: String, client: AgentClient)] = [("a", AgentClient(transport: Bots([bot]), token: "t")), ("b", AgentClient(transport: Bots([bot]), token: "t"))]
        let twin = await LegacyBrowserOwner.find(bot: bot, among: twins)
        XCTAssertNil(twin)
    }

    private actor Bots: AgentTransport {
        let bots: Set<String>
        init(_ bots: Set<String>) { self.bots = bots }
        func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
            let id = path.hasPrefix("/v0/bots/") ? String(path.dropFirst("/v0/bots/".count)) : ""
            guard bots.contains(id) else { return HTTP1Response(status: 404, body: Data(#"{"error":"not_found"}"#.utf8)) }
            return HTTP1Response(status: 200, body: Data(#"{"bot":{"id":"\#(id)","workspaceId":"w","agent":{"id":"agent"}}}"#.utf8))
        }
        func close() {}
    }

    // MARK: The box

    func testTheOwnerBeatsTheBox() {
        XCTAssertEqual(route(owner: "direct-pro", LiveBrowserBox(instanceId: mlID, host: "prep-ml"), agent: mlID, [pro, ml]), .computer("direct-pro"))
    }

    func testTheBoxsInstanceIdRoutesThroughThatComputer() {
        // The id decides, whatever the box's own host says.
        XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: "prep-pro"), [air, pro, ml]), .computer("direct-ml"))
        XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: nil), [pro, ml]), .computer("direct-ml"))
    }

    func testTheBoxBeatsTheChatsRecordedComputer() {
        // The browser lives on the box's bridge, not on the chat's computer.
        XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: "prep-ml"), agent: proID, [pro, ml]), .computer("direct-ml"))
    }

    func testABoxIdNoComputerHasFallsBackToTheChatsRecordedComputer() {
        let box = LiveBrowserBox(instanceId: "zzzzzzzzzzzzzzzzzzzzzzzz", host: "prep-ml")
        XCTAssertEqual(route(box, agent: proID, [pro, air, ml]), .computer("direct-pro"))
        // With no recorded computer either: unavailable, never the box's host.
        XCTAssertEqual(route(box, [pro, air, LegacyLinkComputer(id: "named-ml", name: "Prep Ml")]), .unavailable(.noneNamed(nil)))
    }

    // MARK: The chat's recorded computer

    func testTheChatsRecordedComputerRoutesThroughTheOneWithThatId() {
        XCTAssertEqual(route(nil, agent: mlID, [air, pro, ml]), .computer("direct-ml"))
        XCTAssertEqual(route(nil, agent: proID, [air, pro, ml]), .computer("direct-pro"))
    }

    func testTwoComputersWithTheSameIdAreNoMatch() {
        let twin = LegacyLinkComputer(id: "twin", name: "Studio", instanceId: mlID)
        XCTAssertEqual(route(nil, agent: mlID, [ml, twin, pro]), .unavailable(.noneNamed(nil)))
        XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: "prep-ml"), [ml, twin, pro]), .unavailable(.noneNamed(nil)))
        // A twin box id leaves the chat's recorded computer to decide.
        XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: "prep-ml"), agent: proID, [ml, twin, pro]), .computer("direct-pro"))
    }

    func testAnIdNoComputerHasIsUnavailable() {
        XCTAssertEqual(route(nil, agent: "zzzzzzzzzzzzzzzzzzzzzzzz", [pro, air, ml]), .unavailable(.noneNamed(nil)))
        XCTAssertEqual(route(nil, [pro, air, ml]), .unavailable(.noneNamed(nil)))
    }

    /// prep-air reports its MAC as its host: no name, the box's host, a
    /// MAC or a display name, ever picks a computer, even one named
    /// exactly so.
    func testAComputerNamedLikeTheHostIsNeverPicked() {
        let named = LegacyLinkComputer(id: "named-air", name: "prep-air")
        let mac = LegacyLinkComputer(id: "named-mac", name: "20:7B:D2:E0:17:37")
        let friendly = LegacyLinkComputer(id: "named-friendly", name: AgentName.friendly("prep-air"))
        XCTAssertEqual(route(LiveBrowserBox(instanceId: nil, host: "prep-air"), [named, mac, friendly]), .unavailable(.noneNamed(nil)))
        XCTAssertEqual(route(LiveBrowserBox(instanceId: nil, host: "20:7B:D2:E0:17:37"), [named, mac, friendly]), .unavailable(.noneNamed(nil)))
        // The session's recorded host and the machine's display name are no
        // part of the route at all.
        let session = Fixture.session("s1", machine: "m1", path: "/work", metadata: ["host": .string("prep-air")])
        guard case .unavailable(.noneNamed(nil)) = LegacyBrowserRoute.resolve(session: session, computers: [named, mac, friendly], box: nil) else { return XCTFail() }
        let macSession = Fixture.session("s2", machine: "m1", path: "/work", metadata: ["host": .string("20:7B:D2:E0:17:37")])
        guard case .unavailable(.noneNamed(nil)) = LegacyBrowserRoute.resolve(session: macSession, computers: [named, mac, friendly], box: nil) else { return XCTFail() }
    }

    // MARK: Reading the recorded computer

    func testTheChatsRecordedComputerIsReadFromItsMetadata() {
        let session = Fixture.session("s1", machine: "m1", path: "/work", metadata: ["agentInstanceId": .string(mlID)])
        XCTAssertEqual(LegacyLinkRoute.agentInstance(session: session), mlID)
        guard case .computer(let id, _) = LegacyBrowserRoute.resolve(session: session, computers: [pro, air, ml], box: nil) else { return XCTFail() }
        XCTAssertEqual(id, "direct-ml")
        var machine = Fixture.machine("m1", active: true, name: "Studio")
        machine.metadata = .object(["displayName": .string("Studio"), "host": .string("prep-ml"), "agentInstanceId": .string(mlID)])
        XCTAssertEqual(LegacyLinkRoute.agentInstance(machine: machine), mlID)
        XCTAssertNil(LegacyLinkRoute.agentInstance(session: nil))
        XCTAssertNil(LegacyLinkRoute.agentInstance(machine: nil))
        XCTAssertNil(LegacyLinkRoute.agentInstance(session: Fixture.session("s2", machine: "m1", path: nil)))
    }

    func testAMalformedRecordedComputerIsNone() {
        let malformed: [JSONValue] = [
            .string("NOPE"), .string(""), .string("Xu3gmj87p4goav2ubm6sw1m2"), .string("1u3gmj87p4goav2ubm6sw1m2"),
            .string("xu3gmj87p4goav2ubm6sw1m"), .string("xu3gmj87p4goav2ubm6sw1m22"), .string("xu3gmj87p4goav2ubm6sw1-2"),
            .string(" xu3gmj87p4goav2ubm6sw1m2"), .number(5),
        ]
        for value in malformed {
            let session = Fixture.session("s1", machine: "m1", path: "/work", metadata: ["agentInstanceId": value])
            XCTAssertNil(LegacyLinkRoute.agentInstance(session: session), "\(value)")
            var machine = Fixture.machine("m1", active: true, name: "Studio")
            machine.metadata = .object(["agentInstanceId": value])
            XCTAssertNil(LegacyLinkRoute.agentInstance(machine: machine), "\(value)")
        }
    }

    // MARK: For display only

    func testTheHostComesFromTheMachineThenTheSession() {
        var machine = Fixture.machine("m1", active: true, name: "Studio")
        machine.metadata = .object(["displayName": .string("Studio"), "host": .string("prep-ml-dev")])
        let session = Fixture.session("s1", machine: "m1", path: "/work", metadata: ["host": .string("session-host")])
        XCTAssertEqual(LegacyLinkRoute.host(session: session, machine: machine), "prep-ml-dev")
        XCTAssertEqual(LegacyLinkRoute.displayName(machine: machine), "Studio")
        XCTAssertEqual(LegacyLinkRoute.host(session: session, machine: nil), "session-host")
        machine.metadata = .object(["displayName": .string("Studio"), "host": .string("  ")])
        XCTAssertEqual(LegacyLinkRoute.host(session: session, machine: machine), "session-host")
        XCTAssertNil(LegacyLinkRoute.host(session: Fixture.session("s2", machine: nil, path: nil), machine: nil))
        XCTAssertNil(LegacyLinkRoute.displayName(machine: nil))
    }

    // MARK: In a container

    /// A process in Docker reports its container's id as its host: the
    /// bridge names its Docker host's agent by id, and a box's host that is
    /// a container's is read without it.
    func testAContainerizedProcessResolvesToTheDockerHost() {
        for container in ["3f2a9c1b7d4e", String(repeating: "ab", count: 32)] {
            XCTAssertNil(LegacyLinkRoute.hostName(container), container)
            // The bridge in a container on prep-ml names prep-ml's agent.
            XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: container), [pro, ml]), .computer("direct-ml"), container)
            // Nothing but the container's name: unavailable, never a match.
            XCTAssertEqual(route(nil, [pro, ml, LegacyLinkComputer(id: "c", name: container)]), .unavailable(.noneNamed(nil)), container)
            // A box whose host is a container's is read without it.
            XCTAssertNil(LiveBrowserBox(instanceId: nil, host: container))
        }
        XCTAssertEqual(LegacyLinkRoute.hostName("prep-ml"), "prep-ml")
        XCTAssertEqual(LegacyLinkRoute.hostName("deadbeef"), "deadbeef")
    }

    // MARK: Unavailable, never asked

    // MARK: The computer with a host workspace

    /// prep-max's id, a node whose agent has no host workspace: every
    /// chat's browser runs on prep-ml's bridge.
    private let maxID = "maxmaxmaxmaxmaxmaxmaxmax"
    private lazy var node = LegacyLinkComputer(id: "direct-max", name: AgentName.friendly("prep-max"), instanceId: maxID)

    func testNoIdAndOneComputerWithAHostWorkspaceRoutesThroughIt() {
        XCTAssertEqual(route(nil, [node, ml], hosts: ["direct-max": false, "direct-ml": true]), .computer("direct-ml"))
        // Not asked: as before, nothing.
        XCTAssertEqual(route(nil, [node, ml]), .unavailable(.noneNamed(nil)))
    }

    func testTwoComputersWithAHostWorkspaceAreNone() {
        XCTAssertEqual(route(nil, [pro, ml], hosts: ["direct-pro": true, "direct-ml": true]), .unavailable(.noneNamed(nil)))
        XCTAssertEqual(route(nil, [node, ml], hosts: ["direct-max": false, "direct-ml": false]), .unavailable(.noneNamed(nil)))
        // One that did not answer is none of them.
        XCTAssertEqual(route(nil, [pro, ml], hosts: ["direct-ml": false]), .unavailable(.noneNamed(nil)))
    }

    func testTheNamedComputerWithoutAHostWorkspaceGoesToTheOneWithOne() {
        // The prep-max chat: its recorded computer has none, prep-ml has one.
        XCTAssertEqual(route(nil, agent: maxID, [node, ml], hosts: ["direct-max": false, "direct-ml": true]), .computer("direct-ml"))
        // A box with none, the same.
        XCTAssertEqual(route(LiveBrowserBox(instanceId: maxID, host: nil), [node, ml], hosts: ["direct-max": false, "direct-ml": true]), .computer("direct-ml"))
        // None else with one: nothing, never the named one anyway.
        XCTAssertEqual(route(nil, agent: maxID, [node, pro], hosts: ["direct-max": false, "direct-pro": false]), .unavailable(.noneNamed(nil)))
        // The named computer did not answer: it is still the one.
        XCTAssertEqual(route(nil, agent: maxID, [node, ml], hosts: ["direct-ml": true]), .computer("direct-max"))
    }

    func testOwnerAndBoxStillComeFirst() {
        let hosts = ["direct-pro": true, "direct-ml": true, "direct-max": false]
        // The owner, even with no host workspace of its own.
        XCTAssertEqual(route(owner: "direct-max", LiveBrowserBox(instanceId: mlID, host: nil), agent: proID, [pro, ml, node], hosts: hosts), .computer("direct-max"))
        // The box beats the recorded computer, both with one.
        XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: nil), agent: proID, [pro, ml, node], hosts: hosts), .computer("direct-ml"))
        // The recorded computer beats the fallback.
        XCTAssertEqual(route(nil, agent: proID, [pro, node], hosts: ["direct-pro": true, "direct-max": true]), .computer("direct-pro"))
        // The same through the chat's record.
        let record = Fixture.session("s1", machine: "m1", path: "/home/prep/happy", metadata: ["agentInstanceId": .string(maxID)])
        guard case .computer(let id, let workspace) = LegacyBrowserRoute.resolve(session: record, computers: [node, ml], box: nil, hostWorkspaces: ["direct-max": false, "direct-ml": true]) else {
            return XCTFail("routed nowhere")
        }
        XCTAssertEqual(id, "direct-ml")
        XCTAssertEqual(workspace, LegacyBrowserWorkspace(sessionID: "s1", path: "/home/prep/happy"), "the chat's own folder and session, never another's")
    }

    func testTheComputersWithAHostWorkspaceAreAsked() async {
        let active = #"{"workspaces":[{"id":"w","status":"active","compute":{"type":"host","path":"/home/prep"}}]}"#
        let runnerOnly = #"{"workspaces":[{"id":"r","status":"active","compute":{"type":"host","runnerId":"x","path":"/p"}}]}"#
        let clients: [(id: String, client: AgentClient)] = [
            ("direct-ml", AgentClient(transport: Workspaces(status: 200, body: active), token: "t")),
            ("direct-max", AgentClient(transport: Workspaces(status: 200, body: #"{"workspaces":[]}"#), token: "t")),
            ("direct-runner", AgentClient(transport: Workspaces(status: 200, body: runnerOnly), token: "t")),
            ("direct-down", AgentClient(transport: Workspaces(status: 500, body: #"{"error":"down"}"#), token: "t")),
        ]
        let hosts = await LegacyBrowserHostComputers.find(among: clients)
        XCTAssertEqual(hosts, ["direct-ml": true, "direct-max": false, "direct-runner": false])
    }

    private actor Workspaces: AgentTransport {
        let status: Int
        let body: String
        init(status: Int, body: String) { self.status = status; self.body = body }
        func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
            guard path == "/v0/workspaces" else { return HTTP1Response(status: 404, body: Data(#"{"error":"not_found"}"#.utf8)) }
            return HTTP1Response(status: status, body: Data(self.body.utf8))
        }
        func close() {}
    }

    func testNoPairedComputerIsUnavailable() {
        XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: "prep-ml"), agent: mlID, []), .unavailable(.noComputers))
    }

    func testSignOutStillClearsTheRetiredPicks() {
        let storage = InMemoryKeyValueStore()
        storage.set(#"{"m1":"direct-pro"}"#, forKey: "relayLinkComputers")
        LocalSettings(storage: storage).clear()
        XCTAssertNil(storage.string(forKey: "relayLinkComputers"))
    }

    // MARK: Reading the box

    func testTheBoxIsReadFromAResultsTextAndStructuredContent() {
        let text: JSONValue = .array([.object(["type": .string("text"), "text": .string("Live view of browser session s1: http://localhost:6090/live/\(String(repeating: "a", count: 32))\nBrowser box: instance_id=\(mlID) host=prep-ml\nThe user's app offers it.")])])
        XCTAssertEqual(LiveBrowserBox.latest(inResult: text), LiveBrowserBox(instanceId: mlID, host: "prep-ml"))
        XCTAssertEqual(LiveBrowserLink.latest(inResult: text)?.box, LiveBrowserBox(instanceId: mlID, host: "prep-ml"))
        let structured: JSONValue = .object(["box": .object(["instance_id": .string(mlID), "host": .string("prep-ml")]), "session_id": .string("s1")])
        XCTAssertEqual(LiveBrowserBox.latest(inResult: structured), LiveBrowserBox(instanceId: mlID, host: "prep-ml"))
        // Only the host when the bridge has no id; a malformed id is left out.
        XCTAssertEqual(LiveBrowserBox.latest(inResult: .string("Browser box: host=prep-ml")), LiveBrowserBox(instanceId: nil, host: "prep-ml"))
        XCTAssertEqual(LiveBrowserBox.latest(inResult: .string("Browser box: instance_id=NOPE host=prep-ml")), LiveBrowserBox(instanceId: nil, host: "prep-ml"))
        XCTAssertNil(LiveBrowserBox.latest(inResult: .string("Browser box: instance_id=NOPE")))
        XCTAssertNil(LiveBrowserBox.latest(inResult: .string("observed")))
        XCTAssertNil(LiveBrowserBox.latest(inResult: nil))
    }

    /// Claude Code keeps the bridge's structured result as one JSON string,
    /// without the `Browser box:` line: the box is read from inside it.
    func testTheBoxIsReadFromAResultKeptAsAJSONString() {
        let kept: JSONValue = .string(#"{"session_id":"s1","live_url":"http://localhost:6090/live/\#(String(repeating: "a", count: 32))","box":{"instance_id":"\#(mlID)","host":"prep-ml"}}"#)
        XCTAssertEqual(LiveBrowserBox.latest(inResult: kept), LiveBrowserBox(instanceId: mlID, host: "prep-ml"))
        XCTAssertEqual(LiveBrowserBox.latest(inResult: .array([.object(["type": .string("text"), "text": kept])])), LiveBrowserBox(instanceId: mlID, host: "prep-ml"))
        // The last one still wins.
        let older: JSONValue = .string(#"{"box":{"instance_id":null,"host":"prep-pro"}}"#)
        XCTAssertEqual(LiveBrowserBox.latest(inResult: .array([older, kept])), LiveBrowserBox(instanceId: mlID, host: "prep-ml"))
        XCTAssertEqual(LiveBrowserBox.latest(inResult: .array([kept, older])), LiveBrowserBox(instanceId: nil, host: "prep-pro"))
        // One level only: a JSON string inside it is not read again.
        let twice: JSONValue = .string(#"{"box":"none","inner":"{\"box\":{\"host\":\"prep-ml\"}}"}"#)
        XCTAssertNil(LiveBrowserBox.latest(inResult: twice))
        XCTAssertNil(LiveBrowserBox.latest(inResult: .string("{not json")))
    }

    func testTheBoxIsNoPartOfTheLinksIdentity() {
        let id = String(repeating: "a", count: 32)
        var named = LiveBrowserLink(id: id)!
        named.box = LiveBrowserBox(instanceId: mlID, host: "prep-ml")
        XCTAssertEqual(named, LiveBrowserLink(id: id))
        XCTAssertEqual(named.at(origin: LiveBrowserLink.lanOrigin)?.box, named.box)
    }

    // MARK: Words

    /// Every language has every word, with the same parameters, and only
    /// English is English.
    func testEveryLanguageHasTheWords() async {
        for language in AppLanguage.supported.map(\.code) { _ = await TranslationCatalog.load(language) }
        let english = TranslationCatalog.browserSources["en"] ?? [:]
        XCTAssertEqual(Set(TranslationCatalog.browserSources.keys), Set(AppLanguage.supported.map(\.code)))
        XCTAssertEqual(english.count, 4)
        for language in AppLanguage.supported.map(\.code) {
            let words = TranslationCatalog.browserSources[language] ?? [:]
            let catalog = TranslationCatalog.catalog(for: language)
            XCTAssertEqual(Set(words.keys), Set(english.keys), language)
            for (key, text) in words {
                XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language) \(key)")
                XCTAssertEqual(text.contains("${machine}"), (english[key] ?? "").contains("${machine}"), "\(language) \(key)")
                if language != "en" { XCTAssertNotEqual(text, english[key], "\(language) \(key) is English") }
            }
            XCTAssertTrue(catalog("native.browser.noComputerNamed", ["machine": "prep-ml"]).contains("prep-ml"), language)
            XCTAssertTrue(catalog("native.browser.severalComputersNamed", ["machine": "prep-ml"]).contains("prep-ml"), language)
        }
    }
}
