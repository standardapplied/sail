import AppKit
import Foundation
import SailAPI
@testable import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailPanels
import SailSession
@testable import SailShell
import Testing

/// Configure's forms and Compute's writes, with no window but the one a sheet needs: a form is left only once the person says so,
/// by every way of showing something else of Configure, and never while its write is under way; a machine is enrolled from its form
/// and its token shown once, and revoked from its page, asked first; whoever may do neither is offered neither; and a form's keys
/// press its primary and back out of it. The answers are the server's recorded ones.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConfigureComputeTests {
    typealias Bench = ConfigureTests.Bench

    /// A form as Configure's guard sees it, saying what the test has it say.
    final class Form: ConfigureForm {
        var busy = false
        var leaving: FormLeaving?
        var submitted = 0, discarded = 0

        func submit() {
            submitted += 1
        }

        func discard() {
            discarded += 1
            leaving = nil
        }
    }

    /// Configure on Compute with its form for a new machine open, `form` the form, and what was asked and told.
    @MainActor
    final class Desk {
        let model = ConfigureModel(defaults: Support.defaults())
        let form = Form()
        var asked: [ConfigureAsk] = []
        var answers: [@MainActor (Bool) -> Void] = []
        var asks = true
        var told: [ConfigurePage] = []
        var kept = 0

        init() {
            model.form = { [form] page, opened in page == .compute && opened == .new ? form : nil }
            model.asks.shows = { [weak self] ask, answer in
                guard let self, asks else { return false }
                asked.append(ask)
                answers.append(answer)
                return true
            }
            model.show(.compute, open: .new)
            model.onChoose = { [weak self] in self?.told.append($0) }
        }
    }

    /// A form that holds nothing to lose is left at once, and let go; one that does is left only once the person says so, by the
    /// side panel, its crumb, a row opened, Back and the jump field alike: kept, nothing moves and the one who asked is told;
    /// discarded, it is let go and what was asked for shows.
    @Test func aFormWithSomethingToLoseIsLeftOnlyOnceThePersonSaysSo() throws {
        let desk = Desk(), model = desk.model
        #expect(model.formShown === desk.form)
        #expect(model.backToList() && model.opened == nil && desk.asked.isEmpty && desk.form.discarded == 1, "nothing to lose: left at once")
        #expect(model.formShown == nil)
        model.open(.new)
        desk.form.leaving = .unsaved
        model.choose(.skills)
        #expect(model.chosen == .compute && model.opened == .new && desk.told == [.compute, .compute], "asked first: nothing moves")
        #expect(desk.asked == [ConfigureAsk(.unsaved)])
        try #require(desk.answers.count == 1)
        desk.answers[0](false)
        #expect(model.opened == .new && desk.form.discarded == 1, "kept: the form stands")
        model.show(.agents, open: .row("a1"), otherwise: { desk.kept += 1 })
        try #require(desk.answers.count == 2)
        desk.answers[1](false)
        #expect(desk.kept == 1 && model.chosen == .compute && model.opened == .new, "kept: Back is told it went nowhere")
        model.show(.agents, open: .row("a1"), otherwise: { desk.kept += 1 })
        try #require(desk.answers.count == 3)
        desk.answers[2](true)
        #expect(model.chosen == .agents && model.opened == .row("a1") && desk.form.discarded == 2 && desk.kept == 1)
        #expect(desk.told.last == .agents, "what shows only once the question is answered is told, so it is held")
    }

    /// While its write is under way a form is not left, and nothing is asked: only its page says what comes back. Where the
    /// question cannot be asked (a sheet is up) the form is kept. Another person's sign-in closes it with nothing asked. Leaving
    /// a row's page asks nothing.
    @Test func aFormIsNotLeftWhileItsWriteIsUnderWayNorWhereItCannotBeAsked() {
        let desk = Desk(), model = desk.model
        desk.form.leaving = .unsaved
        desk.form.busy = true
        model.backToList()
        model.choose(.company)
        #expect(model.chosen == .compute && model.opened == .new && desk.asked.isEmpty)
        desk.form.busy = false
        desk.asks = false
        model.show(.skills, otherwise: { desk.kept += 1 })
        #expect(model.chosen == .compute && model.opened == .new && desk.kept == 1 && desk.form.discarded == 0)
        model.closeOpened()
        #expect(model.opened == nil && desk.asked.isEmpty)
        model.open(.row("n1"))
        model.choose(.skills)
        #expect(model.chosen == .skills && desk.asked.isEmpty && desk.form.discarded == 0, "a row's page is no form")
    }

    /// A form that did what it was for is let go with nothing asked, whatever it held: its list shows, or the page of the row it made.
    @Test func aFormThatDidWhatItWasForIsLetGoWithNothingAsked() {
        let desk = Desk(), model = desk.model
        desk.form.leaving = .unsaved
        model.finish()
        #expect(model.opened == nil && desk.asked.isEmpty && desk.form.discarded >= 1)
        model.open(.new)
        desk.form.leaving = .unsaved
        model.finish(showing: .row("n9"))
        #expect(model.opened == .row("n9") && desk.asked.isEmpty)
        let discarded = desk.form.discarded
        model.finish()
        #expect(model.opened == .row("n9") && desk.form.discarded == discarded, "no form shows: nothing is finished")
    }

    /// An admin is offered to enroll a machine, of either kind; the form sends its kind and name once, busy and not left meanwhile;
    /// the answer's token is shown once and held by the form alone, the machine listed at once; leaving then asks, in the token's
    /// words; Done lets the token go and shows the list.
    @Test func aMachineIsEnrolledFromItsFormAndItsTokenShownOnce() async throws {
        let bench = try await Bench()
        let configure = ConfigureModel(defaults: Support.defaults()), compute = bench.pages.compute, form = compute.enrollment
        configure.form = { [pages = bench.pages] in pages.form(of: $0, $1) }
        configure.onChoose = { [pages = bench.pages] page in pages.show(page, open: configure.opened) }
        form.onDone = { configure.finish() }
        var asked: [ConfigureAsk] = []
        configure.asks.shows = { ask, answer in
            asked.append(ask)
            answer(false)
            return true
        }
        configure.choose(.compute)
        try await bench.answer("GET /v1/runners", "runners")
        await bench.until { bench.pages.foundation?.state == .listed }
        #expect(compute.enrolls && bench.pages.adds(.compute) == ConnectorWords.enrollMachine && bench.pages.adds(.company) == nil)
        configure.open(.new)
        #expect(configure.formShown === form && form.draft.offered == [.mac, .cloud] && form.leaving == nil && !form.busy)
        form.submit()
        #expect(form.sending == nil, "no name: nothing is sent")
        form.draft.kind = .cloud
        form.draft.name = "hetzner-eu-2"
        #expect(form.leaving == .unsaved)
        form.submit()
        form.submit()
        let sent = try await bench.asked("POST /v1/runners/enroll")
        let body = try #require(sent.request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] })
        #expect(body == ["name": "hetzner-eu-2", "kind": "cloud_incus"] && form.busy)
        configure.backToList()
        #expect(configure.opened == .new && asked.isEmpty, "not left while its write is under way")
        sent.answer(try Wire.answer("runner-enrolled-cloud", seq: 2))
        await form.sending?.value
        let token = try #require(form.token)
        let shown = token.name == "hetzner-eu-2" && token.connectURL == "wss://sail.example.com/v1/runner/connect" && !token.token.isEmpty && token.command?.contains(token.token) == true
        #expect(shown && !form.busy && form.draft.name.isEmpty)
        #expect(bench.store.foundations.runners?.value?.contains { $0.id == token.id } == true, "the machine is listed as the store hears of it")
        #expect(bench.lines.filter { $0 == "POST /v1/runners/enroll" }.count == 1, "sent once")
        configure.backToList()
        #expect(asked == [ConfigureAsk(ConnectorWords.tokenLeave)] && configure.opened == .new && form.token != nil, "leaving would lose the token: asked first")
        form.submit()
        #expect(configure.opened == .new && form.token != nil, "no key that presses a form's primary lets the token go")
        form.done()
        #expect(configure.opened == nil && form.token == nil && asked.count == 1, "Done: the token is let go, and the list shows")
        #expect(bench.pages.shown?.open == nil)
    }

    /// The page of a machine just enrolled draws the server's command with the token masked, and its Copy takes it whole.
    @Test func theCommandIsDrawnWithItsTokenMasked() throws {
        let answer = try Wire.answer("runner-enrolled-cloud", seq: 1)
        let token = RunnerTokenShown(try (try Endpoint<RunnerEnrolled>.enrollRunner(RunnerEnroll(name: "m", kind: .cloud))).decode(answer))
        let row = try #require(EnrolledPageView(token: token, done: {}, configure: ConfigureModel(defaults: Support.defaults())).commandRow)
        let masked = row.drawn == token.maskedCommand && row.secret, hidden = !row.drawn.contains(token.token)
        let whole = row.value == token.command && row.value.contains(token.token)
        #expect(masked, "drawn as the kit masks it")
        #expect(hidden, "the token is not drawn")
        #expect(whole, "and Copy takes it whole")
    }

    /// A refusal is said on the form in the server's words, with no token, and what was typed stays to be sent again; typing lets
    /// the refusal go. A member is offered a Mac alone; a viewer nothing.
    @Test func aRefusedEnrolmentSaysWhyAndKeepsWhatWasTyped() async throws {
        let bench = try await Bench()
        let form = bench.pages.compute.enrollment
        bench.pages.show(.compute, open: .new)
        form.draft.kind = .cloud
        form.draft.name = "eu"
        form.submit()
        try await bench.answer("POST /v1/runners/enroll", "refusal-runner-enroll-not-admin")
        await form.sending?.value
        let refusal = try #require(form.draft.refusal)
        #expect(!refusal.said.isEmpty && form.token == nil && form.draft.name == "eu" && !form.busy && form.leaving == .unsaved)
        form.draft.name = "eu-2"
        #expect(form.draft.refusal == nil)
        form.discard()
        #expect(form.draft.name.isEmpty && form.leaving == nil)
        let viewer = try await Bench(admin: false)
        viewer.pages.show(.compute, open: .new)
        #expect(!viewer.pages.compute.enrolls && viewer.pages.adds(.compute) == nil && viewer.pages.compute.enrollment.draft.offered.isEmpty)
        viewer.pages.compute.enrollment.draft.name = "mine"
        viewer.pages.compute.enrollment.submit()
        #expect(viewer.pages.compute.enrollment.sending == nil && !viewer.lines.contains("POST /v1/runners/enroll"))
    }

    /// Another person signing in while an enrolment is on its way holds nothing of it: no token, no draft.
    @Test func anEnrolmentAnsweredAfterAnotherSignInShowsNoToken() async throws {
        let bench = try await Bench()
        let form = bench.pages.compute.enrollment
        bench.pages.show(.compute, open: .new)
        form.draft.name = "studio"
        form.submit()
        let sent = try await bench.asked("POST /v1/runners/enroll")
        let sending = try #require(form.sending)
        bench.pages.use(SessionStore(client: SailClient(transport: StreamDesk(), token: "another")))
        sent.answer(try Wire.answer("runner-enrolled-mac", seq: 2))
        await sending.value
        #expect(form.token == nil && form.draft.name.isEmpty && !form.busy)
    }

    /// A kind chosen with no name typed yet is kept while the form's page is away (the window hidden) and as the person's sign-in
    /// is read again; a kind they may no longer enroll gives way to one they may.
    @Test func aKindChosenIsKeptWhileItsPageIsAwayAndAsTheSignInIsReadAgain() async throws {
        let bench = try await Bench()
        let form = bench.pages.compute.enrollment
        bench.pages.show(.compute, open: .new)
        form.draft.kind = .cloud
        bench.pages.show(nil)
        bench.pages.show(.compute, open: .new)
        #expect(form.draft.kind == .cloud && form.leaving == nil, "hidden and back")
        bench.pages.standingChanged()
        #expect(form.draft.kind == .cloud, "the sign-in read again")
        bench.pages.standing = { AgentsStanding(admin: false, writes: true) }
        bench.pages.standingChanged()
        #expect(form.draft.kind == .mac && form.draft.offered == [.mac])
    }

    /// Another person signing in between Revoke's question and its answer sends nothing to either store; one signing in between
    /// the revoke and the server's answer hears nothing of it: no page told gone, no refusal kept.
    @Test func aRevokeAnsweredAfterAnotherSignInTouchesNothing() async throws {
        let bench = try await Bench()
        let compute = bench.pages.compute
        var revoked: [String] = []
        compute.onRevoked = { revoked.append($0) }
        bench.pages.show(.compute, open: .row(ConfigureTests.cloud))
        try await bench.answer("GET /v1/runners", "runners")
        await bench.until { compute.machine?.state == .shown }
        let another = SessionStore(client: SailClient(transport: StreamDesk(), token: "another"))
        bench.holdsAnswers = true
        compute.askRevoke()
        let answer = try #require(bench.held.first)
        bench.pages.use(another)
        answer(true)
        #expect(compute.revoke.sending == nil && !bench.lines.contains { $0.hasPrefix("DELETE") }, "asked of one store, answered under another: nothing is sent")
        bench.pages.use(bench.store)
        bench.pages.show(.compute, open: .row(ConfigureTests.cloud))
        bench.holdsAnswers = false
        compute.askRevoke()
        let sent = try await bench.asked("DELETE /v1/runners/\(ConfigureTests.cloud)")
        let revoking = try #require(compute.revoke.sending)
        bench.pages.use(another)
        sent.answer(try Wire.answer("refusal-runner-delete-not-found", seq: 2))
        await revoking.value
        bench.pages.use(bench.store)
        bench.pages.show(.compute, open: .row(ConfigureTests.cloud))
        #expect(revoked.isEmpty && compute.machine?.refusal == nil, "answered after another sign-in: nothing is told, nothing kept")
    }

    /// A machine's page says what the kit says of it; an admin revokes a cloud server, asked first on a sheet whose purpose is to
    /// destroy; refused, the server's words stand on its page; revoked, the page is told gone and the machine leaves the list.
    /// Kept, nothing is sent. Who may not revoke is offered no Revoke and asked nothing.
    @Test func aMachineIsRevokedFromItsPageAskedFirst() async throws {
        let bench = try await Bench()
        let compute = bench.pages.compute
        var revoked: [String] = []
        compute.onRevoked = { revoked.append($0) }
        bench.pages.show(.compute, open: .row(ConfigureTests.cloud))
        #expect(compute.machine?.state == .reading)
        try await bench.answer("GET /v1/runners", "runners")
        await bench.until { compute.machine?.state == .shown }
        let machine = try #require(compute.machine)
        #expect(machine.title == "cloud-eu-1" && machine.kind == ConnectorWords.cloudServer && machine.revocable && !machine.revoking)
        #expect(machine.facts.map(\.title).prefix(2) == [ConnectorWords.status, ConnectorWords.sandboxes] && bench.pages.title(of: .compute, open: .row(ConfigureTests.cloud)) == "cloud-eu-1")
        bench.confirms = false
        compute.askRevoke()
        #expect(bench.asked == [ConfigureAsk(title: machine.revokeAsk, body: ConnectorWords.revokeSaid, confirm: ConnectorWords.revoke, weight: .destroys)])
        #expect(compute.revoke.sending == nil && !bench.lines.contains { $0.hasPrefix("DELETE") }, "kept: nothing is sent")
        bench.confirms = true
        compute.askRevoke()
        let refused = try await bench.asked("DELETE /v1/runners/\(ConfigureTests.cloud)")
        #expect(compute.machine?.revoking == true)
        compute.askRevoke()
        #expect(bench.asked.count == 2, "one at a time")
        refused.answer(try Wire.answer("refusal-runner-delete-not-found", seq: 2))
        await compute.revoke.sending?.value
        #expect(compute.machine?.refusal?.isEmpty == false && compute.machine?.revoking == false && revoked.isEmpty)
        compute.askRevoke()
        try await bench.asked("DELETE /v1/runners/\(ConfigureTests.cloud)").answer(HTTPResponse(status: 204, headers: ["seq": "3"], body: Data()))
        await compute.revoke.sending?.value
        #expect(revoked == [ConfigureTests.cloud] && compute.machine?.state == .gone && compute.machine?.refusal == nil)
        #expect(bench.store.foundations.runners?.value?.contains { $0.id == ConfigureTests.cloud } == false)
        bench.pages.show(.compute)
        #expect(compute.machine == nil && bench.asked.count == 3, "the list shows: no machine's page is drawn")
        let viewer = try await Bench(admin: false)
        viewer.pages.show(.compute, open: .row(ConfigureTests.cloud))
        try await viewer.answer("GET /v1/runners", "runners")
        await viewer.until { viewer.pages.compute.machine?.state == .shown }
        #expect(viewer.pages.compute.machine?.revocable == false)
        viewer.pages.compute.askRevoke()
        #expect(viewer.asked.isEmpty && viewer.pages.compute.revoke.sending == nil, "who may not revoke is asked nothing")
    }

    /// While one machine's revoke is under way another's may not be asked, and the model says so.
    @Test func aRevokeUnderWayHoldsOffEveryOtherRevoke() async throws {
        let bench = try await Bench()
        let compute = bench.pages.compute
        bench.pages.show(.compute, open: .row(ConfigureTests.cloud))
        try await bench.answer("GET /v1/runners", "runners")
        await bench.until { compute.machine?.state == .shown }
        compute.askRevoke()
        let sent = try await bench.asked("DELETE /v1/runners/\(ConfigureTests.cloud)")
        bench.pages.show(.compute, open: .row("run_00000000000070008000000000000002"))
        #expect(compute.revoke.busy && compute.machine?.revocable == true && compute.machine?.revoking == false)
        compute.askRevoke()
        #expect(bench.asked.count == 1, "one at a time")
        let revoking = try #require(compute.revoke.sending)
        sent.answer(try Wire.answer("refusal-runner-delete-not-found", seq: 2))
        await revoking.value
        #expect(!compute.revoke.busy)
    }

    /// A form's keys, as the window gives them to Configure's host: the registry's key for a form's primary and Save press it, and
    /// a cancel passed up from a field backs out of the form; no other key does, and none while no form shows or the host is hidden.
    @Test func aFormsKeysPressItsPrimaryAndBackOutOfIt() throws {
        let desk = Desk(), defaults = Support.defaults()
        let pages = ConfigurePages(company: CompanyPageModel(server: CompanyServer()))
        let host = ConfigureHost(rootView: ConfigureSurface(shell: ShellModel(defaults: defaults), configure: desk.model, pages: pages, mono: MonoFaces(try LabelFont(directory: LookTests.fonts))))
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
            ))
        }
        let commandReturn = try key("\r", .command), commandS = try key("s", .command), bareReturn = try key("\r", []), shiftCommandS = try key("s", [.command, .shift])
        #expect(Keys.chord(.submitForm).pressed(by: commandReturn) && !Keys.chord(.submitForm).pressed(by: bareReturn))
        #expect(Keys.fires(.submitForm, in: [.form]) && Keys.fires(.save, in: [.form]) && !Keys.fires(.submitForm, in: [.thread]))
        #expect(host.performKeyEquivalent(with: commandReturn) && desk.form.submitted == 1)
        #expect(host.performKeyEquivalent(with: commandS) && desk.form.submitted == 2)
        #expect(!host.performKeyEquivalent(with: shiftCommandS) && !host.performKeyEquivalent(with: bareReturn) && desk.form.submitted == 2)
        host.isHidden = true
        #expect(!host.performKeyEquivalent(with: commandS) && desk.form.submitted == 2, "hidden, the key is the menu's")
        host.isHidden = false
        host.cancelOperation(nil)
        #expect(desk.model.opened == nil && desk.form.discarded == 1, "Escape from a field backs out, as Cancel does")
        #expect(!host.performKeyEquivalent(with: commandS) && desk.form.submitted == 2, "no form shows: the key is the menu's")
    }

    /// In Settings' window: Back from a form that holds what was typed asks on a sheet, Keep editing its default; kept, Settings stays
    /// on the form and Back goes nowhere; discarded, it goes back and the form opens empty next time. The main window going
    /// elsewhere asks nothing and leaves the form as it stands, and opening Settings on a form gives its fields the keys, not the list.
    @Test func backFromAFormAsksOnASheetAndTheMainWindowLeavesItAlone() async throws {
        let (shell, _) = try await CompanyTests.reading(as: CompanyTests.admin, server: "Harbor Works"), settings = shell.settings
        let brought = Support.unshown(shell), configure = settings.configure, form = settings.pages.compute.enrollment
        settings.show(ConfigurePlace(.compute))
        let keys = configure.keysAsked
        settings.show(ConfigurePlace(.compute, open: .new))
        #expect(settings.model.place == ConfigurePlace(.compute, open: .new) && configure.keysAsked == keys && shell.keyContexts.contains(.form))
        form.draft.name = "studio"
        shell.bringForward(shell.window)
        shell.choose(destination: .tasks)
        #expect(settings.question == nil && !shell.keyContexts.contains(.form) && configure.opened == .new && form.draft.name == "studio")
        shell.showSettings(nil)
        try #require(brought.settingsKey)
        shell.goBack(nil)
        let asking = try #require(settings.question)
        #expect(asking.confirm.title == FormWords.discard && asking.cancel.title == FormWords.keepEditing && asking.confirm.kind == .destructive && asking.cancel.isDefault)
        Support.press(asking.cancel)
        #expect(await Support.until { settings.question == nil })
        #expect(configure.opened == .new && form.draft.name == "studio" && settings.model.history.pending == nil && settings.model.canGoBack)
        shell.goBack(nil)
        Support.press(try #require(settings.question).confirm)
        #expect(await Support.until { settings.question == nil })
        #expect(settings.model.place == ConfigurePlace(.compute) && form.draft.name.isEmpty && settings.pages.shown?.open == nil && shell.channels.tasksChosen)
    }
}
