import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailPanels
import SailSession
@testable import SailShell
import Testing

/// A channel's Environment in the Channels section over the store, the store over recorded answers a test gives through the real
/// path, in a window never ordered in: the switch that shows it and lets it go, what its sections say to who may change it and who
/// may not, a channel not set up, a read that failed, a change heard live, and the Change sheet's save, its field refusal and the
/// Environment changed since it was read.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct EnvironmentPaneTests {
    typealias Bench = ChannelsViewTests.Bench
    static let ada = ThreadPaneTests.ada, bob = ThreadPaneTests.bob
    static let read = "GET /v1/channels/\(Wire.channel)/environment", put = "PUT /v1/channels/\(Wire.channel)/environment"

    /// The recorded answer `name`, of the recorded channel, true at `seq`, as `change` leaves it.
    static func answer(_ name: String, seq: Int, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> HTTPResponse {
        try Wire.answer(name, seq: seq) { body in
            body["channel_id"] = Wire.channel
            change(&body)
        }
    }

    /// The section launched as Bob, Environment chosen on the header's switch, its read answered with `name` at `cursor`, what he
    /// may do as recorded, or as `may` says (`change` and `set_up`).
    @discardableResult
    static func onTheEnvironment(_ bench: Bench, may: [String: Bool]? = nil, _ name: String = "environment", at cursor: Int = 5) async throws -> StreamDesk.Opened {
        bench.view.environment.timeZone = TimeZone(identifier: "UTC") ?? .current
        let opened = try await ThreadPaneTests.launch(bench, as: bob)
        #expect(bench.view.pick(.environment))
        #expect(bench.view.environment.shows == .reading && bench.view.pane.isHidden && !bench.view.environment.isHidden)
        try await bench.asked(read).answer(try answer(name, seq: cursor) { body in
            if let may { body["may"] = may }
        })
        await bench.until { bench.view.environment.shows != .reading }
        bench.view.layoutSubtreeIfNeeded()
        return opened
    }

    static func facts(_ bench: Bench) throws -> SailShell.EnvironmentFacts {
        guard case let .shown(facts) = bench.view.environment.shows else { throw Unshown(shows: bench.view.environment.shows) }
        return facts
    }

    struct Unshown: Error {
        let shows: EnvironmentShows
    }

    @Test func itShowsTheEnvironmentsSectionsAndIsLetGoWhenAnotherViewIsChosen() async throws {
        let bench = try Bench()
        try await Self.onTheEnvironment(bench)
        let facts = try Self.facts(bench)
        #expect(facts.repositories == [.init("app", "github.com/acme/app")])
        #expect(facts.computer == [.init("CPU", "4 cores"), .init("Memory", "8 GB"), .init("Disk", "50 GB")] && facts.computerSaid.isEmpty)
        #expect(facts.template == .init(rows: [.init("Version", "v3"), .init("Saved by", "Ada Lovelace"), .init("Saved", "Today at 08:30"), .init("Note", "Added the toolchain.")]))
        #expect(facts.agents == ["Claude Code", "Codex"] && facts.changes)
        let heads = try #require(bench.view.environment.page.column).blocks.compactMap { $0.view as? SectionHead }
        #expect(heads.map(\.name.stringValue) == ["REPOSITORIES", "SIZE", "TEMPLATE", "AGENTS"] && heads.map { $0.actions.map(\.title) } == [["Change"], ["Change"], [], []])
        #expect(bench.view.pick(.threads) && bench.store.environment == nil && bench.view.environment.isHidden)
    }

    /// Under the agents, the channel's default agent: None until one is set; its menu lists None and each agent the Environment
    /// offers, the one it is checked; a choice asks the channel's own write, shown at once and off while it is on its way; the
    /// channel's change, heard live, is what it says next.
    @Test func theDefaultAgentIsChosenFromTheAgentsAndFollowsTheChannel() async throws {
        let bench = try Bench()
        let stream = try await Self.onTheEnvironment(bench)
        let page = bench.view.environment.page
        let offered = [EnvironmentFacts.DefaultAgent.Choice(id: "claude-code", name: "Claude Code"), .init(id: "codex", name: "Codex")]
        #expect(try Self.facts(bench).defaultAgent == .init(offered: offered, chosen: nil))
        #expect(page.defaultAgent?.title == "None" && page.defaultAgent?.isEnabled == true && page.said.suffix(4) == ["Agents", "Claude Code", "Codex", "Default agent · None"])
        let items = EnvironmentView.items(.init(offered: offered, chosen: "codex"))
        #expect(items.map(\.row.title) == ["None", "Claude Code", "Codex"] && items.map { $0.row.current == true } == [false, false, true])
        page.onDefaultAgent("codex")
        let write = try await bench.asked("PATCH /v1/channels/\(Wire.channel)")
        #expect(try JSONSerialization.jsonObject(with: write.request.body ?? Data()) as? [String: String] == ["default_agent": "codex"])
        await bench.until { page.defaultAgent?.title == "Codex" }
        #expect(page.defaultAgent?.isEnabled == false && page.defaultAgent?.why == PanelWords.writing && page.said.last == "Default agent · Codex off")
        write.answer(try Wire.answer("channel-renamed", seq: 6) { $0["id"] = Wire.channel; $0["name"] = "app"; $0["default_agent"] = "codex" })
        await bench.until { page.defaultAgent?.isEnabled == true }
        #expect(page.defaultAgent?.title == "Codex" && bench.store.me?.channels.first?.defaultAgent == "codex")
        stream.write(try Wire.frame("channel-changed", id: 21))
        await bench.until { page.defaultAgent?.title == "None" }
        #expect(try Self.facts(bench).defaultAgent?.chosen == nil)
    }

    /// A default agent the Environment no longer offers is said by its name all the same, and a channel that offers no agent and
    /// has no default shows no row.
    @Test func aDefaultAgentNoLongerOfferedIsStillSaidAndNoneOfferedShowsNoRow() throws {
        #expect(EnvironmentFacts.DefaultAgent(offered: [.init(id: "codex", name: "Codex")], chosen: "claude-code").said == "Claude Code")
        #expect(EnvironmentFacts.DefaultAgent(offered: [], chosen: "new-harness").said == "new-harness")
        let page = EnvironmentView(look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        page.show(.shown(EnvironmentFacts(repositories: [], computer: [], template: .init(), agents: [], changes: false)))
        #expect(page.defaultAgent == nil && page.said.last == "Agents")
    }

    /// While it is read the page stands skeleton rows under its heads and the one line a slow read adds under them; read, neither
    /// stays.
    @Test func theReadingPageKeepsOneSlowLineAndReadKeepsNone() throws {
        let page = EnvironmentView(look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        func slow(_ view: NSView) -> [SlowLine] { (view as? SlowLine).map { [$0] } ?? view.subviews.flatMap(slow) }
        func bars(_ view: NSView) -> [Skeleton] { (view as? Skeleton).map { [$0] } ?? view.subviews.flatMap(bars) }
        page.show(.reading)
        #expect(slow(page).map(\.waitsOn) == ["Waiting for the server"] && !bars(page).isEmpty)
        page.show(.shown(EnvironmentFacts(repositories: [], computer: [], template: .init(), agents: [], changes: false)))
        #expect(slow(page).isEmpty && bars(page).isEmpty, "a skeleton stayed on the page read")
    }

    /// Who the server says may not change it is told the same facts with no Change, and a channel not set up says who can set it
    /// up; who it says may set it up is offered Set Up. Their `whoami` decides neither.
    @Test func whoMayNotChangeItIsOfferedNothing() async throws {
        let viewer = try Bench()
        try await Self.onTheEnvironment(viewer, may: ["change": false, "set_up": false, "template": false])
        let seen = try Self.facts(viewer)
        #expect(!seen.changes)
        let bare = try Bench()
        try await Self.onTheEnvironment(bare, may: ["change": false, "set_up": false, "template": false], "environment-not-set-up")
        #expect(bare.view.environment.shows == .notSetUp(setsUp: false) && bare.view.environment.page.state?.isHidden == false)
        let setter = try Bench()
        try await Self.onTheEnvironment(setter, "environment-not-set-up")
        #expect(setter.view.environment.shows == .notSetUp(setsUp: true))
    }

    /// Under the size, the person's own workspaces that kept their old size by name, and how many others did.
    @Test func whatKeptItsOldSizeIsSaidByNameForTheirOwnAndCountedForOthers() {
        let own = ChannelEnvironment.Computer.Kept(workspace: "t-1a2b3c4d", reason: "The workspace is stopped.")
        #expect(EnvironmentFacts.said(.init(cpu: 4, memory: "8GB", disk: "50GB", pending: true, keptOldSize: 3, failed: [own])) == [
            "Running sandboxes are taking the new size.", "t-1a2b3c4d kept its old size: The workspace is stopped.", "2 other sandboxes kept their old size.",
        ])
        #expect(EnvironmentFacts.said(.init(cpu: 4, memory: "8GB", disk: "50GB", keptOldSize: 1)) == ["1 sandbox kept its old size."])
        #expect(EnvironmentFacts.said(.init(cpu: 4, memory: "8GB", disk: "50GB", keptOldSize: 1, failed: [own])) == ["t-1a2b3c4d kept its old size: The workspace is stopped."])
    }

    /// With no size set, what a new thread's computer is: none until a size lets a template be built, or one at the size of the
    /// template built before.
    @Test func noSizeSaysWhatANewThreadsComputerIs() {
        #expect(EnvironmentFacts.unsized(templateBuilt: false) == ["A template is built only at a size, so threads here get no sandbox until one is set."])
        #expect(EnvironmentFacts.unsized(templateBuilt: true) == ["New threads’ sandboxes take the size their template was built at."])
    }

    @Test func aReadThatFailedSaysWhyAndIsAskedAgain() async throws {
        let bench = try Bench()
        _ = try await ThreadPaneTests.launch(bench, as: Self.bob)
        #expect(bench.view.pick(.environment))
        try await bench.asked(Self.read).reply(.failure(.unreachable("The network connection was lost.")))
        await bench.until { bench.view.environment.shows != .reading }
        #expect(bench.view.environment.shows == .failed(.unreachable("The network connection was lost.")))
        bench.view.environment.page.onTryAgain()
        try await bench.asked(Self.read).answer(try Self.answer("environment", seq: 5))
        await bench.until { (try? Self.facts(bench)) != nil }
    }

    /// Changed by someone else while it shows: the new values in place, the template saying it is stale, no banner of its own.
    @Test func aChangeHeardLiveIsDrawnInPlace() async throws {
        let bench = try Bench()
        let stream = try await Self.onTheEnvironment(bench)
        stream.write(try Wire.frame("environment-changed", id: 6) { $0["channel_id"] = Wire.channel })
        await bench.until { (try? Self.facts(bench))?.repositories.count == 2 }
        let template = try Self.facts(bench).template
        #expect(template.notices == [.init(.warning, "Repositories changed: build the template to include them.", line: "Ask an admin to build it.")])
        stream.write(try Wire.frame("environment-changed-building", id: 7) { $0["channel_id"] = Wire.channel })
        await bench.until { (try? Self.facts(bench))?.template.build != nil }
        let build = try #require(try Self.facts(bench).template.build)
        #expect(build.title == "Building the template" && build.at == "step 11 of 18" && build.foot == "You can close this; the build keeps going on the server." && !build.buildsAgain)
    }

    /// Change opens the sheet; Save Changes sends what was edited over the tag read, and the change made ends the sheet.
    @Test func changeSavesOverTheTagReadAndEndsTheSheet() async throws {
        let bench = try Bench()
        try await Self.onTheEnvironment(bench)
        bench.view.environment.page.onChange()
        let sheet = try #require(bench.view.environment.sheet)
        #expect(bench.window.attachedSheet === sheet && sheet.save.title == "Save changes")
        sheet.rows.sizes.onChoose(.large)
        Support.press(sheet.save)
        let put = try await bench.asked(Self.put)
        #expect(put.request.headers["If-Match"] == "9774e4831b84")
        #expect(put.request.body == Data(#"{"computer":{"cpu":8,"disk":"100GB","memory":"16GB"}}"#.utf8))
        #expect(sheet.save.busyWord == "Saving" && !sheet.cancel.isEnabled)
        put.answer(try Self.answer("environment-put", seq: 9))
        await bench.until { bench.view.environment.sheet == nil }
        let after = try Self.facts(bench)
        #expect(bench.store.environmentWrite == nil && after.repositories.count == 2)
    }

    /// Change Environment, a window of its own, is fitted again as its window is made narrower under it.
    @Test func theChangeSheetFitsTheWindowAsItNarrows() async throws {
        let bench = try Bench(width: ThreadComputerTests.wide)
        try await Self.onTheEnvironment(bench)
        bench.view.environment.page.onChange()
        let sheet = try #require(bench.view.environment.sheet)
        let wide = Double(sheet.frame.width), narrow = 420.0
        bench.window.setContentSize(NSSize(width: narrow, height: 640))
        bench.view.layoutSubtreeIfNeeded()
        let fits = narrow - 2 * ChangeEnvironmentSheet.inset
        #expect(wide > fits && abs(Double(sheet.frame.width) - fits) < 0.5, "the sheet stayed \(sheet.frame.width) wide in a window \(narrow) wide")
        sheet.withdraw()
    }

    /// A refusal naming a field stands under it; the Environment changed since it was read is said with who changed it and when, and
    /// Save Changes then sends the edits over theirs, or Start Over takes theirs.
    @Test func aRefusalStandsUnderItsFieldAndAStaleOneOffersStartOver() async throws {
        let bench = try Bench()
        try await Self.onTheEnvironment(bench)
        bench.view.environment.page.onChange()
        let sheet = try #require(bench.view.environment.sheet)
        sheet.rows.sizes.onChoose(.large)
        Support.press(sheet.save)
        try await bench.asked(Self.put).answer(HTTPResponse(status: 422, body: Data(
            #"{"error":{"code":"invalid_request","message":"The request is invalid.","field_errors":[{"field":"repositories[0].path","message":"A folder has no spaces."}]},"schema_version":1}"#.utf8
        )))
        await bench.until { !sheet.model.underWay }
        #expect(sheet.rows.paths[0].error == nil && sheet.refusal?.tone == .error, "a path not sent is refused over the foot")
        Support.type("app two", into: sheet.rows.paths[0])
        Support.press(sheet.save)
        try await bench.asked(Self.put).answer(HTTPResponse(status: 422, body: Data(
            #"{"error":{"code":"invalid_request","message":"The request is invalid.","field_errors":[{"field":"repositories[0].path","message":"A folder has no spaces."}]},"schema_version":1}"#.utf8
        )))
        await bench.until { !sheet.model.underWay }
        #expect(sheet.rows.paths[0].error == "A folder has no spaces." && sheet.refusal == nil)
        Support.type("app", into: sheet.rows.paths[0])
        Support.press(sheet.save)
        try await bench.asked(Self.put).answer(try Wire.answer("refusal-environment-stale", seq: 0))
        try await bench.asked(Self.read).answer(try Self.answer("environment-put", seq: 8))
        await bench.until { sheet.model.theirs != nil }
        #expect(sheet.refusal?.tone == .warning && sheet.refusal?.action?.title == "Start over" && sheet.model.fields.size == .large)
        #expect(sheet.refusal?.said.string.contains("Ada Lovelace changed it at 09:00. Save changes puts yours in place of theirs; Start over shows theirs.") == true)
        Support.press(try #require(sheet.refusal?.action))
        #expect(sheet.model.fields.repos.map(\.path) == ["app", "web"] && sheet.model.fields.size == .medium && sheet.refusal == nil && sheet.model.tag == "de3de696850a")
    }
}
