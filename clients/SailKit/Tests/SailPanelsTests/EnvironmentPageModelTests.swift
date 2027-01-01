import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

/// A channel's Environment as the phone reads it, from the recorded wire: where its template stands in one line, its repositories,
/// its size and its template's version and note; a channel with none says so; a read under way or failed says that.
@Suite struct EnvironmentPageModelTests {
    private static let instant = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private let sam = "fde_00000000000000000000000000000001"

    private func environment(_ name: String = "environment", _ change: (inout [String: Any]) -> Void = { _ in }) throws -> ChannelEnvironment {
        try ConfigurePanelModelTests.read(.environment(channel: "c"), name, change)
    }

    private func told(_ name: String) throws -> ChannelEnvironment {
        let frame = try #require(try Goldens.object("wire/\(name).json")["data"] as? [String: Any])
        let object = try JSONSerialization.data(withJSONObject: try #require(frame["object"]))
        return try SailJSON.decode(ChannelEnvironment.self, from: object, route: "environment.changed")
    }

    private func facts(_ environment: ChannelEnvironment?, me: String? = nil, names: [String: String] = [:]) throws -> EnvironmentFacts {
        var facts = EnvironmentFacts()
        facts.environment = environment
        facts.me = me
        facts.names = names
        facts.now = try Self.instant.parse("2026-11-11T18:00:00.000Z")
        facts.timeZone = TimeZone(identifier: "UTC") ?? .current
        return facts
    }

    @Test func aCurrentTemplateSaysWhatNewThreadsStartFromAndListsWhatItHolds() throws {
        let page = EnvironmentPageModel(try facts(try environment(), names: [sam: "Sam"]))
        #expect(page.state == .shown)
        #expect(page.head == EnvironmentPageModel.Head(title: "Current", detail: "New threads start from v3.", glyph: .done))
        #expect(page.repositories == [EnvironmentPageModel.Row(title: "github.com/acme/app", detail: "app")])
        #expect(page.size == EnvironmentPageModel.Row(title: "4 cores · 8 GB memory", detail: "50 GB disk"))
        #expect(page.sizeNotes.isEmpty)
        #expect(page.template == EnvironmentPageModel.Row(title: "v3", detail: "Saved Today at 08:30 by Sam"))
        #expect(page.note == "Added the toolchain.")
        let mine = EnvironmentPageModel(try facts(try environment(), me: sam))
        #expect(mine.template?.detail == "Saved Today at 08:30 by you")
        let stale = EnvironmentPageModel(try facts(try environment { body in
            var template = body["template"] as? [String: Any] ?? [:]
            template["stale"] = true
            body["template"] = template
        }))
        #expect(EnvironmentPageModel(try facts(try environment())).template?.detail == "Saved Today at 08:30", "who saved it, unknown, is not said")
        #expect(stale.head?.detail == "Repositories changed: build the template to include them.")
    }

    @Test func aBuildUnderWaySaysItsStepAndWhoStartedIt() throws {
        let page = EnvironmentPageModel(try facts(try told("stream-environment-changed-building"), names: [sam: "Sam"]))
        #expect(page.head?.title == "Building" && page.head?.glyph == .working)
        #expect(page.head?.detail == "Step 11 of 18 · started by Sam at 08:30")
        #expect(page.repositories.map(\.title) == ["github.com/acme/app", "github.com/acme/web"])
        let unnamed = EnvironmentPageModel(try facts(try told("stream-environment-changed-building")))
        #expect(unnamed.head?.detail == "Step 11 of 18 · started at 08:30", "one whose name is not held is not named")
    }

    @Test func anEditSaysWhoEditsItAndSince() throws {
        let ada = "fde_00000000000000000000000000000003"
        let page = EnvironmentPageModel(try facts(try told("stream-environment-changed-editing"), names: [ada: "Ada"]))
        #expect(page.head == EnvironmentPageModel.Head(title: "Being edited", detail: "Ada has been editing this template since 09:00.", glyph: .waiting))
        let mine = EnvironmentPageModel(try facts(try told("stream-environment-changed-editing"), me: ada))
        #expect(mine.head?.detail == "You have been editing this template since 09:00.")
    }

    @Test func whereNothingIsBuiltTheHeadHasItsWordsAndNoGlyph() throws {
        for missing in [
            try environment { body in body["template"] = (body["template"] as? [String: Any])?.merging(["state": "missing"]) { $1 } },
            try environment { body in body["template"] = nil },
        ] {
            let page = EnvironmentPageModel(try facts(missing))
            #expect(page.head?.title == FoundationWords.noTemplate && page.head?.glyph == nil)
        }
    }

    @Test func aStateTheAppDoesNotKnowIsSaidInItsWordWithNoGlyph() throws {
        let later = try environment { body in body["template"] = (body["template"] as? [String: Any])?.merging(["state": "archiving"]) { $1 } }
        let page = EnvironmentPageModel(try facts(later))
        #expect(page.head?.title == "Archiving" && page.head?.glyph == nil)
    }

    @Test func aChannelWithNoEnvironmentSaysSoAndAReadSaysWhereItStands() throws {
        let none = EnvironmentPageModel(try facts(try environment("environment-not-set-up")))
        #expect(none.state == .notSetUp && none.head == nil && none.repositories.isEmpty && none.size == nil && none.template == nil)
        #expect(EnvironmentPageModel(try facts(nil)).state == .reading)
        var failed = try facts(nil)
        failed.failed = .unreachable("down")
        #expect(EnvironmentPageModel(failed).state == .failed(SailError.unreachable("down").description, mayTryAgain: true))
    }
}
