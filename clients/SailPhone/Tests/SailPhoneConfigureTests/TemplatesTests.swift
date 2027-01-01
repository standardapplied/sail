import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
import SailPanels
@testable import SailPhoneConfigure
import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailPhoneShell
import SailSession
import Testing

/// The templates' pages over the demo's server: their models held while a path holds them and not by a page, what was typed kept and
/// asked about, each act and its refusal, said even where its page went, going back once what a page is of is done with, and the
/// terminal asked for and let go.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TemplatesTests {
    private final class Standing {
        var now = AgentsStanding(admin: true, writes: true)
    }

    /// The demo's templates, whose writes wait for the test where it gates them.
    private struct Gate: DemoScript {
        let templates: DemoTemplates
        let gated: Bool
        let answers = WaitQueue<Bool>()

        func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
            if gated, request.method != .get, request.path.hasPrefix("/v1/templates") { _ = await answers.next() }
            return await templates.answer(request, goldens: goldens)
        }
    }

    /// The person's Terminals as a test plays them: what was asked of them, answered as the test says.
    @MainActor
    private final class Terminals {
        var asked: [(slug: String, shown: @MainActor (String) -> Void, refused: @MainActor (String?) -> Void)] = []
        var closed: [String] = []

        var door: TemplateTerminals {
            TemplateTerminals(
                open: { [unowned self] slug, _, _, shown, refused in asked.append((slug, shown, refused)) }, row: { "row/" + $0 },
                close: { [unowned self] in closed.append($0) }
            )
        }
    }

    @MainActor
    private final class Rig {
        let server: DemoServer
        let session: PhoneSession
        let standing = Standing()
        let terminals = Terminals()
        let gate: Gate
        let pages: TemplatePages
        let shell: PhoneShellModel

        init(_ mode: DemoTemplates.Mode, write: DemoTemplates.Write, gated: Bool, start: Bool) async {
            gate = Gate(templates: DemoTemplates(mode: mode, write: write), gated: gated)
            server = DemoServer(goldens: Goldens.root, scripts: [gate])
            session = PhoneSession(client: SailClient(transport: server, token: "demo"))
            let standing = standing
            pages = TemplatePages(standing: { standing.now }, terminals: terminals.door)
            shell = PhoneShellModel(phase: .signedIn(Me(person: .init(id: "p", name: "P"), server: .init(id: "s"), channels: [], inboxOpen: 0)))
            guard start else { return }
            session.start()
            await until { [session] in session.store.me != nil }
        }

        var path: [PhoneDestination] { shell.path(of: .home) }
        var toast: String? { shell.toasts.shown?.words }

        func push(_ place: ConfigurePlace) {
            shell.push(.configure(place))
        }

        func until(_ condition: @escaping @MainActor () -> Bool, _ what: Comment = "never came true", at: SourceLocation = #_sourceLocation) async {
            #expect(await Turns.until(10) { condition() }, what, sourceLocation: at)
        }

        func release() {
            gate.answers.put(true)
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

    private static func rig(_ mode: DemoTemplates.Mode = .full, write: DemoTemplates.Write = .ok, gated: Bool = false, start: Bool = true) async -> Rig {
        await Rig(mode, write: write, gated: gated, start: start)
    }

    private static func rows(_ held: TemplatesListHold) -> [TemplatesListModel.Row] {
        if case let .listed(rows) = held.model.state { rows } else { [] }
    }

    private static let notAdmin = "Only an admin who is a member of this channel builds and edits its template."
    private static let held = "Template 'data' is referenced by 1 thread; cannot delete a template still selected on threads."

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
        await rig.until { !held.hold.shows }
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
        await rig.until { held.model.form == nil }
        #expect(held.hold.shows, "the list stays held")
    }

    @Test func anUntypedFormIsLeftWithoutAsking() async {
        let rig = await Self.rig()
        let held = await rig.form()
        #expect(held.model.form != nil)
        rig.shell.pop(.configure(.newTemplate))
        #expect(!held.hold.asksLeave && rig.path.last == .configure(.templates))
        await rig.until { held.model.form == nil }
    }

    @Test func aCreateLeftOnItsWayAsksNothingAndItsRefusalIsSaid() async {
        let rig = await Self.rig(write: .refused, gated: true)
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
        rig.release()
        await rig.until { rig.pages.unsaid.bySlug["web-app"] != nil }
        #expect(rig.toast == "web-app: Template 'web-app' already exists.")
        await rig.until { !held.hold.shows }
        #expect(rig.session.store.namedTemplateWrites.isEmpty)
    }

    // MARK: What is said once the page went

    @Test func aBuildRefusedAfterBackIsSaidOnItsRowAndKeptForItsPage() async {
        let rig = await Self.rig(write: .refused, gated: true)
        let list = await rig.list()
        let held = await rig.page("data")
        held.model.build()
        rig.shell.pop(.configure(.template("data")))
        #expect(held.hold.shows, "held until its write settles")
        rig.release()
        await rig.until { rig.pages.unsaid.bySlug["data"] != nil }
        #expect(rig.toast == nil, "the list is on screen, which says it on the row")
        #expect(list.problem(of: Self.rows(list)[1])?.said == Self.notAdmin)
        await rig.until { !held.hold.shows }
        list.dismiss("data")
        #expect(rig.pages.unsaid.bySlug.isEmpty)
    }

    @Test func refusedWithNeitherItsRowNorItsPageOnScreenItIsToastedToo() async {
        let rig = await Self.rig(write: .refused, gated: true)
        let held = await rig.page("data")
        held.model.build()
        rig.shell.selectTab(.home)
        rig.release()
        await rig.until { rig.toast != nil }
        #expect(rig.toast == "Data analysis: " + Self.notAdmin && rig.pages.unsaid.bySlug["data"]?.problem.said == Self.notAdmin)
        await rig.until { !held.hold.shows }
    }

    @Test func aRowsDeleteRefusedAfterTheListWasLeftIsSaidWhenItIsShownAgain() async {
        let rig = await Self.rig(write: .refused, gated: true)
        let held = await rig.list()
        held.delete("data")
        rig.shell.selectTab(.home)
        rig.release()
        await rig.until { !held.hold.shows }
        #expect(rig.toast == "Data analysis: " + Self.held)
        let again = await rig.list()
        #expect(again !== held && again.problem(of: Self.rows(again)[1])?.said == Self.held)
    }

    @Test func aChangeLeftOnItsWayHasItsRefusalSaid() async {
        let rig = await Self.rig(write: .refused, gated: true)
        let held = await rig.page("data")
        rig.change(held)
        held.model.form?.fields.typeURL("nope", row: 0)
        held.model.submit()
        rig.shell.selectTab(.home)
        rig.release()
        await rig.until { rig.pages.unsaid.bySlug["data"] != nil }
        #expect(rig.pages.unsaid.bySlug["data"]?.problem.said == "Sail clones over HTTPS or SSH from a host it can reach.")
        await rig.until { !held.hold.shows }
    }

    @Test func aWriteTakenAfterItsPageWentSaysNothing() async {
        let rig = await Self.rig(gated: true)
        let held = await rig.page("data")
        held.model.build()
        rig.shell.selectTab(.home)
        rig.release()
        await rig.until { !held.hold.shows }
        #expect(rig.pages.unsaid.bySlug.isEmpty && rig.toast == nil)
    }

    @Test func shownAgainBeforeTheAnswerThePageSaysItItself() async {
        let rig = await Self.rig(write: .refused, gated: true)
        let held = await rig.page("data")
        held.model.build()
        rig.shell.pop(.configure(.template("data")))
        let again = await rig.page("data")
        rig.release()
        await rig.until { again.model.refusal != nil }
        #expect(again === held && rig.pages.unsaid.bySlug.isEmpty)
    }

    // MARK: A new template

    @Test func aTemplateMadeTakesTheFormsPlaceAndNoFreshFormIsBegun() async {
        let rig = await Self.rig()
        let held = await rig.form()
        held.model.form?.slug = "web-app"
        held.model.create()
        await rig.until { rig.path.last == .configure(.template("web-app")) }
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

    @Test func aChangeAnsweredOnAnotherTabStillGoesBack() async {
        let rig = await Self.rig(gated: true)
        let held = await rig.page("data")
        rig.change(held)
        held.model.form?.name = "Data"
        held.model.submit()
        rig.shell.selectTab(.inbox)
        rig.release()
        await rig.until { rig.path.last == .configure(.template("data")) }
        #expect(held.model.form == nil && rig.shell.tab == .inbox)
    }

    @Test func aStaleChangeIsStartedOverAndSaved() async {
        let rig = await Self.rig(write: .stale)
        let held = await rig.page("data")
        rig.change(held)
        held.model.form?.fields.typeURL("github.com/acme/other", row: 0)
        held.model.submit()
        await rig.until { held.model.form?.theirs != nil }
        held.model.startOver()
        #expect(held.model.form?.name == "Backend Platform" && held.model.form?.underWay == false)
        held.model.form?.fields.typeURL("github.com/acme/other", row: 0)
        held.model.submit()
        await rig.until { held.model.form == nil }
        #expect(rig.path.last == .configure(.template("data")) && held.model.page.name == "Backend Platform")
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
            await rig.until { !held.hold.shows }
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
        #expect(held.hold.shows && rig.session.store.namedTemplateWrites["data"]?.underWay == true, "kept until its write settles")
    }

    @Test func deletedFromItsPageItGoesBack() async {
        let rig = await Self.rig()
        let held = await rig.page("data")
        held.delete()
        await rig.until { rig.path.last == .configure(.templates) }
    }

    @Test func aDeleteRefusedStaysOnThePage() async {
        let rig = await Self.rig(write: .refused)
        let stays = await rig.page("data")
        stays.delete()
        await rig.until { stays.model.refusal != nil }
        stays.settle()
        #expect(!stays.deleted && rig.path.last == .configure(.template("data")))
    }

    @Test func deletedFromItsPageOnAnotherTabItStillGoesBack() async {
        let rig = await Self.rig(gated: true)
        let held = await rig.page("data")
        held.delete()
        rig.shell.selectTab(.inbox)
        rig.release()
        await rig.until { rig.path.last == .configure(.templates) }
    }

    @Test func goneBySomeoneElsesDeleteThePageStaysAndSaysSo() async {
        let rig = await Self.rig()
        let list = await rig.list()
        let held = await rig.page("data")
        list.delete("data")
        await rig.until { held.model.page.state == .gone }
        held.settle()
        #expect(rig.path.last == .configure(.template("data")))
    }

    @Test func takeOverAsksFirstNamingWhoAndIsDroppedOnceTheyAreNotEditing() async {
        let rig = await Self.rig()
        let held = await rig.page("ios")
        // The names are read beside the templates, and may land after them.
        await rig.until { [session = rig.session] in !session.store.namedTemplates.names.isEmpty }
        held.askTakeOver()
        #expect(held.takingOver?.name == "Ada Lovelace" && held.model.busy == nil && rig.session.store.namedTemplateWrites.isEmpty)
        #expect(held.takingOver?.said.hasPrefix("Ada Lovelace has been editing it since ") == true)
        held.model.takeOver()
        await rig.until { held.model.page.offers.contains(.discard) }
        held.settle()
        #expect(held.takingOver == nil)
    }

    @Test func confirmedTakeOverIsSent() async throws {
        let rig = await Self.rig()
        let held = await rig.page("ios")
        held.askTakeOver()
        held.takeOver(try #require(held.takingOver))
        await rig.until { held.model.page.offers.contains(.discard) }
    }

    @Test func aSaveThatCannotBeSentSaysWhy() async {
        let rig = await Self.rig()
        let held = await rig.page("ml")
        held.note = "Linters."
        held.asksNote = true
        rig.session.store.stop()
        held.save()
        #expect(held.asksNote && held.unsendable == ChannelConnection.signedOut.said)
    }

    @Test func aPageAskedForAnotherSessionIsItsOwnAndTheFirstIsLetGo() async {
        let rig = await Self.rig()
        let first = await rig.page("data")
        first.asksDelete = true
        #expect(rig.pages.page("data", for: rig.session).asksDelete, "a page drawn again finds what is asked")
        let other = await Self.rig()
        let second = rig.pages.page("data", for: other.session)
        #expect(second !== first && first.hold.closed && !second.asksDelete)
    }

    // MARK: Reading again

    @Test func theListIsReadAgainAsItShows() async {
        let rig = await Self.rig()
        let held = await rig.list()
        let reads = await rig.server.asked.filter { $0.method == .get && $0.path == "/v1/templates" }.count
        await held.appear(in: rig.shell).value
        #expect(await rig.server.asked.filter { $0.method == .get && $0.path == "/v1/templates" }.count == reads + 1)
    }

    @Test func aHoldTheStoreWouldNotGiveIsTakenOnceItAsks() async {
        let rig = await Self.rig(start: false)
        let holds = ConfigureHolds(store: rig.session.store, kinds: [], templates: true)
        holds.appear(following: rig.session)
        rig.session.start()
        await rig.until { rig.session.store.namedTemplates.list.value != nil }
        holds.disappear()
    }

    // MARK: The terminal and the way in

    @Test func continueEditingShowsTheTerminalOverThePageOrSaysWhyNot() async {
        let rig = await Self.rig()
        let held = await rig.page("ml")
        held.openTerminal()
        held.openTerminal()
        #expect(rig.terminals.asked.map(\.slug) == ["ml"] && held.opening)
        rig.terminals.asked[0].refused("This runner offers no terminal.")
        #expect(!held.opening && held.terminalRefusal == "This runner offers no terminal." && rig.path.last == .configure(.template("ml")))
        held.openTerminal()
        #expect(held.terminalRefusal == nil)
        rig.terminals.asked[1].refused(nil)
        #expect(!held.opening && held.terminalRefusal == nil)
        held.openTerminal()
        rig.terminals.asked[2].shown("row/ml")
        #expect(rig.path.last == .terminal("row/ml") && !held.opening && held.hold.shows)
    }

    @Test func withNoTerminalsTheButtonComesBack() async {
        let rig = await Self.rig()
        let pages = TemplatePages(standing: { AgentsStanding(admin: true, writes: true) })
        let held = pages.page("ml", for: rig.session)
        held.openTerminal()
        #expect(!held.opening)
    }

    @Test func theEditEndedTheTerminalIsLetGoOnceNothingShowsIt() async {
        let rig = await Self.rig()
        let held = await rig.page("ml")
        held.openTerminal()
        rig.terminals.asked[0].shown("row/ml")
        held.model.discard()
        await rig.until { !held.model.page.offers.contains(.continueEditing) && held.model.busy == nil }
        held.settle()
        #expect(rig.terminals.closed.isEmpty, "the terminal's page is on the path")
        rig.shell.pop(.terminal("row/ml"))
        await rig.until { rig.terminals.closed.contains("ml") }
    }

    @Test func thePageLeftItsTerminalIsLetGo() async {
        let rig = await Self.rig()
        let held = await rig.page("ml")
        held.openTerminal()
        held.settle()
        #expect(rig.terminals.closed.isEmpty)
        rig.shell.pop(.configure(.template("ml")))
        await rig.until { rig.terminals.closed.contains("ml") }
    }

    @Test func aTerminalAnsweredOnceThePageAndItsHoldWentIsNotShown() async {
        let rig = await Self.rig()
        weak var gone: TemplatePageHold?
        do {
            let held = await rig.page("ml")
            held.openTerminal()
            gone = held
        }
        rig.shell.pop(.configure(.template("ml")))
        await rig.until { gone == nil }
        rig.terminals.asked.first?.shown("row/ml")
        #expect(rig.path.last == .configure(.templates))
    }

    @Test func theEnvironmentLeadsToTheTemplateItsChannelUses() async {
        let rig = await Self.rig()
        _ = await rig.list()
        #expect(EnvironmentScreen.template(rig.session.store, channel: DemoCompany.recordedChannel) == "backend")
        #expect(EnvironmentScreen.template(rig.session.store, channel: "another") == nil)
    }

    @Test func aTemplateNotBuiltSaysSoWithNoGlyph() async {
        let rig = await Self.rig()
        let held = await rig.page("data")
        #expect(held.model.page.standing == "Not built" && held.model.page.glyph == nil)
    }

    @Test func oneWhoMayChangeNothingIsOfferedNothing() async {
        let rig = await Self.rig(.member)
        rig.standing.now = AgentsStanding(admin: false, writes: true)
        let held = await rig.page("data")
        #expect(held.model.page.offers.isEmpty)
    }
}
