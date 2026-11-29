import XCTest
@testable import HappyCore
import HappyStore
import HappyWire

/// Which paired computer a Happy CLI chat's links open through
/// (docs/browser-proxy.addons.md, Routing): the box the request names, by
/// its instance id, else by its host's name. Never a picker, never a pick
/// kept from before.
final class LegacyLinkRouteTests: XCTestCase {
    private typealias Fixture = LegacyHomeFixtures

    private let proID = "proproproproproproproprp"
    private let mlID = "xu3gmj87p4goav2ubm6sw1m2"
    private lazy var pro = LegacyLinkComputer(id: "direct-pro", name: AgentName.friendly("prep-pro"), instanceId: proID)
    private let air = LegacyLinkComputer(id: "direct-air", name: AgentName.friendly("prep-air"))
    private lazy var ml = LegacyLinkComputer(id: "direct-ml", name: AgentName.friendly("prep-ml"), instanceId: mlID)

    private func route(owner: String? = nil, _ box: LiveBrowserBox?, host: String? = nil, displayName: String? = nil, _ computers: [LegacyLinkComputer]) -> LegacyLinkRoute {
        LegacyLinkRoute.resolve(owner: owner, box: box, host: host, displayName: displayName, computers: computers)
    }

    // MARK: The chat's own computer

    /// The prep-ml media manager case: an agent's own chat (a bot's mirror)
    /// goes through that agent's connection, whatever else is paired, the
    /// names say, or was picked before.
    func testAnAgentConnectionsChatRoutesThroughItsOwnConnection() {
        let storage = InMemoryKeyValueStore()
        storage.set(#"{"m1":"direct-pro"}"#, forKey: "relayLinkComputers")
        _ = LocalSettings(storage: storage)
        XCTAssertEqual(route(owner: "direct-ml", nil, host: "prep-pro", displayName: "Prep Pro", [pro, air, ml]), .computer("direct-ml"))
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

    func testTheBoxsInstanceIdRoutesThroughThatComputer() {
        // The id wins over every name, the machine's and the box's own.
        let box = LiveBrowserBox(instanceId: mlID, host: "prep-pro")
        XCTAssertEqual(route(box, host: "prep-air", displayName: "Prep Pro", [air, pro, ml]), .computer("direct-ml"))
        XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: nil), [pro, ml]), .computer("direct-ml"))
    }

    func testAnIdNoComputerHasFallsBackToTheBoxsHost() {
        // The app stored another id (or none) for the box: its host decides.
        let box = LiveBrowserBox(instanceId: "zzzzzzzzzzzzzzzzzzzzzzzz", host: "prep-ml")
        XCTAssertEqual(route(box, host: "prep-pro", [pro, air, LegacyLinkComputer(id: "direct-ml", name: "Prep Ml")]), .computer("direct-ml"))
        // Two computers claiming the id: neither is certain, the host decides.
        let twin = LegacyLinkComputer(id: "twin", name: "Studio", instanceId: mlID)
        XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: "prep-ml"), [ml, twin]), .computer("direct-ml"))
    }

    func testTheBoxsHostBeatsTheMachinesHostAndDisplayName() {
        XCTAssertEqual(route(LiveBrowserBox(instanceId: nil, host: "prep-air"), host: "prep-pro", displayName: "prep-pro", [pro, air]), .computer("direct-air"))
        XCTAssertEqual(route(LiveBrowserBox(instanceId: nil, host: "studio"), host: "prep-pro", [pro, air]), .unavailable(.noneNamed("studio")))
    }

    // MARK: The machine's host, for a request that names no box

    func testTheMachinesHostRoutesThroughTheComputerNamedLikeIt() {
        // The computers are shown as "Prep Pro" and so on; the host's own
        // spelling, case, spaces, a host suffix and a dev daemon's -dev match.
        for host in ["prep-pro", "PREP-PRO", "  Prep Pro ", "prep-pro.local", "prep-pro-dev", "prep-pro-DEV"] {
            XCTAssertEqual(route(nil, host: host, [air, pro, ml]), .computer("direct-pro"), host)
        }
        XCTAssertEqual(LegacyLinkRoute.matchKey("prep-pro-dev"), LegacyLinkRoute.matchKey("prep-pro"))
        XCTAssertEqual(LegacyLinkRoute.stripDev("-dev"), "-dev")
    }

    func testTheDisplayNameNeverOverridesTheHost() {
        // The machine is shown as "prep-pro" but its host is prep-air.
        XCTAssertEqual(route(nil, host: "prep-air", displayName: "prep-pro", [pro, air]), .computer("direct-air"))
        XCTAssertEqual(route(nil, host: "studio", displayName: "prep-pro", [pro, air]), .unavailable(.noneNamed("studio")))
        // Only with no host known at all is it matched.
        XCTAssertEqual(route(nil, host: nil, displayName: "prep-pro", [pro, air]), .computer("direct-pro"))
    }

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
    /// answer is the Docker host, which the bridge names, and the
    /// container's name is never compared.
    func testAContainerizedProcessResolvesToTheDockerHost() {
        for container in ["3f2a9c1b7d4e", String(repeating: "ab", count: 32)] {
            XCTAssertNil(LegacyLinkRoute.hostName(container), container)
            // The bridge in a container on prep-ml names prep-ml's agent.
            XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: container), host: container, [pro, ml]), .computer("direct-ml"), container)
            // The machine's host is the container's: the box's host decides.
            XCTAssertEqual(route(LiveBrowserBox(instanceId: nil, host: "prep-ml"), host: container, [pro, ml]), .computer("direct-ml"), container)
            // Nothing but the container's name: unavailable, never a match.
            XCTAssertEqual(route(nil, host: container, [pro, ml, LegacyLinkComputer(id: "c", name: container)]), .unavailable(.noneNamed(nil)), container)
            // A box whose host is a container's is read without it.
            XCTAssertNil(LiveBrowserBox(instanceId: nil, host: container))
        }
        XCTAssertEqual(LegacyLinkRoute.hostName("prep-ml"), "prep-ml")
        XCTAssertEqual(LegacyLinkRoute.hostName("deadbeef"), "deadbeef")
    }

    // MARK: Unavailable, never asked

    func testNoMatchIsUnavailableNamingTheBox() {
        XCTAssertEqual(route(nil, host: "studio", [pro, air]), .unavailable(.noneNamed("studio")))
        XCTAssertEqual(route(nil, host: "studio-dev", [pro, air]), .unavailable(.noneNamed("studio")))
        XCTAssertEqual(route(nil, [pro]), .unavailable(.noneNamed(nil)))
        XCTAssertEqual(route(nil, host: "   ", [pro]), .unavailable(.noneNamed(nil)))
    }

    func testTwoComputersNamedAlikeAreUnavailable() {
        let twin = LegacyLinkComputer(id: "direct-pro-2", name: "prep-pro")
        XCTAssertEqual(route(nil, host: "prep-pro", [pro, twin, air]), .unavailable(.severalNamed("prep-pro")))
        // The box's id still tells them apart.
        XCTAssertEqual(route(LiveBrowserBox(instanceId: proID, host: "prep-pro"), [pro, twin, air]), .computer("direct-pro"))
    }

    func testNoPairedComputerIsUnavailable() {
        XCTAssertEqual(route(LiveBrowserBox(instanceId: mlID, host: "prep-ml"), host: "prep-ml", []), .unavailable(.noComputers))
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
