import Foundation
import SailAPI
import SailPanels
@testable import SailPhoneConfigure
import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailPhoneShell
import SailSession
import Testing

/// The templates' pages over the demo's server: their models held while a path holds them and not by a page, what was typed kept and
/// asked about, each act and its refusal, going back once what a page is of is done with, and the terminal asked for.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TemplatesTests {
    private final class Standing {
        var now = AgentsStanding(admin: true, writes: true)
    }

    @MainActor
    private final class Rig {
        let session: PhoneSession
        let standing = Standing()
        let pages: TemplatePages
        let shell: PhoneShellModel

        init(_ mode: DemoTemplates.Mode, write: DemoTemplates.Write) async {
            session = PhoneSession(client: SailClient(transport: DemoServer(goldens: Goldens.root, scripts: [DemoTemplates(mode: mode, write: write)]), token: "demo"))
            let standing = standing
            pages = TemplatePages(standing: { standing.now })
            shell = PhoneShellModel(phase: .signedIn(Me(person: .init(id: "p", name: "P"), server: .init(id: "s"), channels: [], inboxOpen: 0)))
            session.start()
            await ConfigureTests.until(session) { [session] in session.store.me != nil }
        }

        var path: [PhoneDestination] { shell.path(of: .home) }

        func push(_ place: ConfigurePlace) {
            shell.push(.configure(place))
        }

        func until(_ condition: @escaping @MainActor () -> Bool) async {
            await ConfigureTests.until(session, condition)
        }

        /// The list's page shown on the path, its templates read.
        func list(read: Bool = true) async -> TemplatesListHold {
            shell.select(.configure(.home))
            push(.templates)
            let held = pages.list(for: session)
            held.hold.appear(in: shell)
            if read { await until { held.model.state != .reading } }
            return held
        }

        /// The new template's form pushed over the list, begun.
        func form() async -> TemplatesListHold {
            let held = await list()
            push(.newTemplate)
            held.hold.appear(in: shell)
            held.hold.syncForm(ready: held.model.mayCreate) { held.model.beginCreating() }
            return held
        }

        /// A template's page pushed over the list, read.
        func page(_ slug: String) async -> TemplatePageHold {
            _ = await list()
            push(.template(slug))
            let held = pages.page(slug, for: session)
            held.hold.appear(in: shell)
            await until { held.model.page.state != .reading }
            return held
        }

        /// The change's form pushed over the page, begun.
        func change(_ held: TemplatePageHold) {
            held.model.beginChanging()
            push(.templateChange(held.model.slug))
            held.hold.appear(in: shell)
            held.hold.syncForm(ready: true) { held.model.beginChanging() }
        }
    }

    private static func rig(_ mode: DemoTemplates.Mode = .full, write: DemoTemplates.Write = .ok) async -> Rig {
        await Rig(mode, write: write)
    }

    private static func rows(_ held: TemplatesListHold) -> [TemplatesListModel.Row] {
        if case let .listed(rows) = held.model.state { rows } else { [] }
    }

    /// The path's changes reach the holds a turn later.
    private static func settle(_ condition: () -> Bool) async {
        while !condition() { await Task.yield() }
    }

    // MARK: The list

    @Test func eachRowSaysItsDefaultItsChannelsAndWhereItStandsInWords() async {
        let rig = await Self.rig()
        let rows = Self.rows(await rig.list())
        #expect(rows.map(\.id) == ["backend", "data", "ios", "legacy", "ml", "web"])
        #expect(rows.map { TemplateRowWords($0).note } == ["Current", "Not built", "Being edited", "Out of date", "Being edited", "Building"])
        #expect(TemplateRowWords(rows[0]).lines == ["Default", "Used by # app"])
        #expect(TemplateRowWords(rows[1]).lines.isEmpty && rows[1].offers == [.makeDefault, .delete])
    }

    @Test func emptyFailedAndMemberLists() async {
        let empty = await Self.rig(.empty)
        #expect((await empty.list()).model.state == .empty)
        let failed = await Self.rig(.failed)
        #expect((await failed.list()).model.state == .failed("The server could not read the templates. Try again in a moment.", mayTryAgain: true))
        let member = await Self.rig(.member)
        member.standing.now = AgentsStanding(admin: false, writes: true)
        #expect(Self.rows(await member.list()).allSatisfy { $0.offers.isEmpty })
    }

    @Test func aRowsDeleteIsRefusedOnItsRowInTheServersWordsAndLetGo() async {
        let rig = await Self.rig(write: .refused)
        let held = await rig.list()
        held.model.delete("data")
        await rig.until { Self.rows(held).contains { $0.refusal != nil } }
        #expect(Self.rows(held)[1].refusal?.problem.said == "Template 'data' is referenced by 1 thread; cannot delete a template still selected on threads.")
        held.model.dismissRefusal("data")
        #expect(Self.rows(held).allSatisfy { $0.refusal == nil })
    }

    @Test func aRowIsMadeTheDefaultAndAnotherDeleted() async {
        let rig = await Self.rig()
        let held = await rig.list()
        held.model.makeDefault("data")
        await rig.until { Self.rows(held).first?.id == "data" }
        #expect(Self.rows(held).map(\.isDefault).filter { $0 }.count == 1)
        held.model.delete("legacy")
        await rig.until { !Self.rows(held).map(\.id).contains("legacy") }
    }

    // MARK: The hold

    @Test func whatWasTypedOutlivesThePageAndGoesWithThePath() async {
        let rig = await Self.rig()
        let held = await rig.form()
        held.model.form?.slug = "web-app"
        let again = rig.pages.list(for: rig.session)
        again.hold.appear(in: rig.shell)
        #expect(again === held && again.model.form?.slug == "web-app", "a page drawn again finds the form")
        rig.shell.selectTab(.inbox)
        rig.shell.selectTab(.home)
        #expect(rig.pages.list(for: rig.session).model.form?.slug == "web-app")
        held.model.form = nil
        rig.shell.selectTab(.home)
        await Self.settle { !held.hold.shows }
        #expect(rig.pages.list(for: rig.session) !== held && rig.session.store.namedTemplates == HeldTemplates())
    }

    @Test func leavingWithWhatWasTypedAsksAndKeepEditingStays() async {
        let rig = await Self.rig()
        let held = await rig.form()
        held.model.form?.name = "Web"
        rig.shell.pop(.configure(.newTemplate))
        #expect(held.hold.asksLeave && rig.path.last == .configure(.newTemplate))
        held.hold.keepEditing()
        #expect(!held.hold.asksLeave && held.model.form?.name == "Web")
        rig.shell.pop(.configure(.newTemplate))
        held.hold.discard()
        #expect(rig.path.last == .configure(.templates))
        await Self.settle { held.model.form == nil }
        #expect(held.hold.shows, "the list stays held")
    }

    @Test func anUntypedFormIsLeftWithoutAsking() async {
        let rig = await Self.rig()
        let held = await rig.form()
        #expect(held.model.form != nil)
        rig.shell.pop(.configure(.newTemplate))
        #expect(!held.hold.asksLeave && rig.path.last == .configure(.templates))
        await Self.settle { held.model.form == nil }
    }

    @Test func aWriteOnItsWayOutlivesThePageAndLeavingItAsksNothing() async {
        let rig = await Self.rig(write: .hangs)
        let held = await rig.form()
        held.model.form?.slug = "web-app"
        held.model.create()
        #expect(held.model.form?.underWay == true)
        let again = rig.pages.list(for: rig.session)
        again.hold.appear(in: rig.shell)
        again.hold.syncForm(ready: true) { again.model.beginCreating() }
        #expect(again === held && again.model.form?.slug == "web-app" && again.model.form?.underWay == true)
        rig.shell.selectTab(.home)
        #expect(!held.hold.asksLeave && rig.path.isEmpty)
        await Self.settle { !held.hold.shows }
        #expect(rig.session.store.namedTemplateWrites["web-app"]?.underWay == true, "the write goes on with no one to say it")
    }

    // MARK: A new template

    @Test func aTemplateMadeTakesTheFormsPlaceAndNoFreshFormIsBegun() async {
        let rig = await Self.rig()
        let held = await rig.form()
        held.model.form?.slug = "web-app"
        held.model.create()
        await Self.settle { rig.path.last == .configure(.template("web-app")) }
        held.hold.syncForm(ready: true) { held.model.beginCreating() }
        #expect(held.model.form == nil && rig.path.suffix(2) == [.configure(.templates), .configure(.template("web-app"))])
    }

    @Test func aRefusedCreateIsSaidUnderItsFieldWithTheFormKept() async {
        let rig = await Self.rig(write: .refused)
        let held = await rig.form()
        held.model.form?.slug = "web-app"
        held.model.create()
        await rig.until { held.model.form?.underWay == false }
        #expect(held.model.form?.problems[.slug] == FieldProblem("Template 'web-app' already exists.", remedy: "Choose another short name."))
        #expect(rig.path.last == .configure(.newTemplate))
    }

    // MARK: A change

    @Test func aChangeTakenGoesBackToThePage() async {
        let rig = await Self.rig()
        let held = await rig.page("data")
        rig.change(held)
        held.model.form?.name = "Data"
        held.model.submit()
        await rig.until { held.model.form == nil }
        held.hold.syncForm(ready: true) { held.model.beginChanging() }
        #expect(rig.path.last == .configure(.template("data")) && held.model.form == nil && held.model.page.name == "Data")
    }

    @Test func aRefusedChangeIsSaidUnderItsRepository() async {
        let rig = await Self.rig(write: .refused)
        let held = await rig.page("data")
        rig.change(held)
        held.model.form?.fields.typeURL("nope", row: 0)
        held.model.submit()
        await rig.until { held.model.form?.underWay == false }
        #expect(held.model.form?.fields.urlsRefused[0]?.said == "Sail clones over HTTPS or SSH from a host it can reach.")
    }

    // MARK: The page's acts

    @Test func eachStateOffersItsActs() async {
        let rig = await Self.rig()
        for (slug, offers) in [
            ("data", [TemplateOffer.build, .change, .makeDefault, .delete]),
            ("ml", [.continueEditing, .save, .discard, .change, .makeDefault, .delete]),
            ("ios", [.takeOver, .change, .makeDefault, .delete]),
        ] {
            let held = await rig.page(slug)
            #expect(held.model.page.offers == offers, "\(slug)")
            rig.shell.selectTab(.home)
            await Self.settle { !held.hold.shows }
        }
        let gone = await rig.page("nope")
        #expect(gone.model.page.state == .gone)
    }

    @Test func aBuildAnEditASaveADiscardAndATakeOverAreTaken() async {
        let rig = await Self.rig()
        let data = await rig.page("data")
        data.model.build()
        await rig.until { data.model.busy == nil && data.model.page.standing == "Building" }
        rig.shell.selectTab(.home)
        let legacy = await rig.page("legacy")
        legacy.model.edit()
        await rig.until { legacy.model.page.offers.contains(.save) }
        legacy.note = "Linters."
        legacy.asksNote = true
        legacy.save()
        #expect(!legacy.asksNote)
        await rig.until { !legacy.model.page.offers.contains(.save) }
        legacy.settle()
        #expect(legacy.note.isEmpty && legacy.model.page.version?.title == "v4")
        rig.shell.selectTab(.home)
        let ios = await rig.page("ios")
        ios.model.takeOver()
        await rig.until { ios.model.page.offers.contains(.discard) }
        ios.model.discard()
        await rig.until { !ios.model.page.offers.contains(.discard) }
    }

    @Test func anEmptyNoteIsSaidOnItsSheetAndGoesWithIt() async {
        let rig = await Self.rig()
        let held = await rig.page("ml")
        held.asksNote = true
        held.save()
        #expect(held.asksNote && held.model.refusal?.problem.said == "Say what changed." && held.model.busy == nil)
        held.asksNote = false
        held.noteDismissed()
        #expect(held.model.refusal == nil)
    }

    @Test func aRefusedActIsKeptWithTheNoteForAnotherTry() async {
        let rig = await Self.rig(write: .refused)
        let held = await rig.page("ml")
        held.note = "Linters."
        held.save()
        await rig.until { held.model.refusal != nil }
        held.settle()
        #expect(held.note == "Linters.")
        #expect(held.model.refusal?.problem.said == "Only an admin who is a member of this channel builds and edits its template.")
    }

    @Test func aWriteOnItsWayHoldsThePageDrawnAgain() async {
        let rig = await Self.rig(write: .hangs)
        let held = await rig.page("data")
        held.model.build()
        let again = rig.pages.page("data", for: rig.session)
        again.hold.appear(in: rig.shell)
        #expect(again === held && again.model.busy == .ask(.build))
        #expect(TemplateOffers.asks(.build, .ask(.build)) && !TemplateOffers.asks(.delete, .ask(.build)))
        rig.shell.selectTab(.home)
        await Self.settle { !held.hold.shows }
        #expect(rig.session.store.namedTemplateWrites["data"]?.underWay == true)
    }

    @Test func deletedFromItsPageItGoesBackAndRefusedItStays() async {
        let rig = await Self.rig()
        let held = await rig.page("data")
        held.delete()
        await rig.until { held.model.page.state == .gone }
        held.settle()
        #expect(rig.path.last == .configure(.templates))

        let refused = await Self.rig(write: .refused)
        let stays = await refused.page("data")
        stays.delete()
        await refused.until { stays.model.refusal != nil }
        stays.settle()
        #expect(!stays.deleted && refused.path.last == .configure(.template("data")))
    }

    @Test func oneWhoMayChangeNothingIsOfferedNothing() async {
        let rig = await Self.rig(.member)
        rig.standing.now = AgentsStanding(admin: false, writes: true)
        let held = await rig.page("data")
        #expect(held.model.page.offers.isEmpty)
    }

    // MARK: The terminal and the way in

    @Test func continueEditingShowsTheTerminalOverThePageOrSaysWhyNot() async {
        let rig = await Self.rig()
        let held = await rig.page("ml")
        var asked: [(slug: String, shown: @MainActor (String) -> Void, refused: @MainActor (String) -> Void)] = []
        let terminals = TemplateTerminals { slug, _, _, shown, refused in asked.append((slug, shown, refused)) }
        held.openTerminal(terminals)
        held.openTerminal(terminals)
        #expect(asked.map(\.slug) == ["ml"] && held.opening)
        asked[0].refused("This runner offers no terminal.")
        #expect(!held.opening && held.terminalRefusal == "This runner offers no terminal." && rig.path.last == .configure(.template("ml")))
        held.openTerminal(terminals)
        #expect(held.terminalRefusal == nil)
        asked[1].shown("row")
        #expect(rig.path.last == .terminal("row") && !held.opening && held.hold.shows)
    }

    @Test func aTerminalAnsweredOnceThePageWasLeftIsNotShownOverAnother() async {
        let rig = await Self.rig()
        let held = await rig.page("ml")
        var shown: (@MainActor (String) -> Void)?
        held.openTerminal(TemplateTerminals { _, _, _, then, _ in shown = then })
        rig.shell.pop(.configure(.template("ml")))
        shown?("row")
        #expect(rig.path.last == .configure(.templates))
    }

    @Test func theEnvironmentLeadsToTheTemplateItsChannelUses() async {
        let rig = await Self.rig()
        _ = await rig.list()
        #expect(EnvironmentScreen.template(rig.session.store, channel: DemoCompany.recordedChannel) == "backend")
        #expect(EnvironmentScreen.template(rig.session.store, channel: "another") == nil)
    }
}
