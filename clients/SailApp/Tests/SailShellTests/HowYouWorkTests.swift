import AppKit
import Foundation
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// Account ▸ How you work (4l): one row in the pane's own grammar, Chat, Terminal and Both as the
/// shared segments, the server's choice chosen, kept by `/v1/me/preferences`, a failed call said
/// under the group as every group says its own; New session offers the new choice the next time
/// it opens.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct HowYouWorkTests {
    init() {
        ExitWatch.install()
    }

    static let put = "PUT /v1/me/preferences"

    /// From now on `desk` keeps How you work as `form`: a load and a save both answer it.
    static func keep(_ form: String, on desk: Desk) async throws {
        await desk.answer(try Exchange("preferences").altered(at: ["session_form"], to: form))
        await desk.answer(try Exchange("preferences-set").altered(at: ["session_form"], to: form))
    }

    static func saves(_ desk: Desk) async -> Int {
        await desk.asked.filter { $0 == put }.count
    }

    /// A click on `form`'s segment, as a person makes it.
    static func click(_ form: FormPreference, in pane: AccountPane) throws {
        let segments = pane.workChoice, index = try #require(segments.choices.firstIndex(of: form))
        let at = segments.rects[index]
        segments.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: NSPoint(x: at.midX, y: at.midY), in: segments))
        segments.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: NSPoint(x: at.midX, y: at.midY), in: segments))
    }

    /// What the group says under its frame, after the error mark.
    static func said(_ pane: AccountPane) -> String {
        pane.workSaid.isHidden ? "" : pane.workSaid.stringValue.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFC} "))
    }

    /// The row is named How you work and says nothing else, its tile neutral, its title in the
    /// row's middle; the segments stand at its trailing edge, Chat, Terminal and Both, the server's
    /// choice chosen, in the pane's look.
    @Test(arguments: [Look.light, .dark])
    func theRowIsTheServersChoiceInSegments(_ look: Look) async throws {
        let (pane, window) = try await AccountPaneTests.signedIn(try Desk(AccountPaneTests.goldens), look: look)
        defer { window.orderOut(nil) }
        let row = pane.workRow, segments = pane.workChoice
        #expect(row.mark == .icon(.layers) && row.title.stringValue == "How you work" && row.detail.stringValue.isEmpty && row.superview === pane.workFrame)
        #expect(segments.choices == [.chat, .terminal, .both] && segments.chosen == .chat && segments.isEnabled && segments.look == look && pane.workSaid.isHidden)
        let box = segments.convert(segments.bounds, to: pane.workFrame), title = row.convert(row.title.frame, to: pane.workFrame)
        let edge = row.convert(row.bounds, to: pane.workFrame).maxX
        #expect(segments.superview === pane.workFrame && box.height == ButtonSize.small.height && abs(box.maxX - edge) < 0.5, "the segments at \(box), the row ends at \(edge)")
        #expect(abs(title.midY - box.midY) < 1 && abs(title.midY - pane.workFrame.bounds.midY) < 1, "the title at \(title), the segments at \(box), in \(pane.workFrame.bounds)")
        #expect(pane.text.hasSuffix("How you work · Chat"), "\(pane.text)")
    }

    /// A click keeps the choice: shown while it is saved, no other taken meanwhile, then the
    /// server's answer shown.
    @Test func aClickKeepsTheChoice() async throws {
        let desk = try Desk(AccountPaneTests.goldens + ["preferences-set"])
        let (pane, window) = try await AccountPaneTests.signedIn(desk)
        defer { window.orderOut(nil) }
        await desk.hold(Self.put)
        try Self.click(.both, in: pane)
        await desk.arrived(during: pane.acting)
        #expect(pane.workChoice.chosen == .both && !pane.workChoice.isEnabled, "the choice is not shown while it is saved")
        try Self.click(.terminal, in: pane)
        await desk.release()
        await pane.acting?.value
        let saves = await Self.saves(desk)
        #expect(saves == 1 && pane.workChoice.chosen == .both && pane.workChoice.isEnabled && pane.workSaid.isHidden)
        #expect(pane.text.hasSuffix("How you work · Both"), "\(pane.text)")
    }

    /// A refused or failed save puts the server's choice back and says why under the group, as
    /// every group says what failed, until the next choice.
    @Test func aFailedSavePutsTheChoiceBackAndSaysWhy() async throws {
        let desk = try Desk(AccountPaneTests.goldens)
        let (pane, window) = try await AccountPaneTests.signedIn(desk)
        defer { window.orderOut(nil) }
        await desk.answer(try Exchange("refusal-invalid-request-preferences-value"))
        try Self.click(.both, in: pane)
        await pane.acting?.value
        let said = pane.workSaid.attributedStringValue
        #expect(pane.workChoice.chosen == .chat && pane.workChoice.isEnabled && Self.said(pane) == "session_form is chat, terminal or both." && pane.workRow.detail.stringValue.isEmpty, "\(pane.text)")
        #expect(said.attribute(.foregroundColor, at: said.length - 1, effectiveRange: nil) as? NSColor == NSColor(Tint(pane.look.error)) && said.attribute(.attachment, at: 0, effectiveRange: nil) == nil, "a mark leads the refusal")
        await desk.answer(Self.put, status: 502)
        try Self.click(.terminal, in: pane)
        await pane.acting?.value
        #expect(pane.workChoice.chosen == .chat && Self.said(pane) == "The control plane at 127.0.0.1:7979 answered with an error (502).", "\(pane.text)")
        try await Self.keep("terminal", on: desk)
        try Self.click(.terminal, in: pane)
        await pane.acting?.value
        #expect(pane.workChoice.chosen == .terminal && pane.workSaid.isHidden)
    }

    /// A save's refusal is done with as the page's others are: once the view is out of sight and
    /// shown again, and at the next load but the one the showing asks.
    @Test func aRefusalIsDoneWithOnceOutOfViewOrAskedAgain() async throws {
        let desk = try Desk(AccountPaneTests.goldens)
        let (pane, window) = try await AccountPaneTests.signedIn(desk)
        defer { window.orderOut(nil) }
        await desk.answer(Self.put, status: 502)
        try Self.click(.both, in: pane)
        await pane.acting?.value
        try #require(!pane.workSaid.isHidden, "\(pane.text)")
        pane.isHidden = true
        pane.isHidden = false
        pane.shown()
        await pane.loading?.value
        #expect(pane.workSaid.isHidden && pane.workChoice.chosen == .chat, "the refusal outlived the view's hiding: \(pane.text)")
        try Self.click(.both, in: pane)
        await pane.acting?.value
        try #require(!pane.workSaid.isHidden, "\(pane.text)")
        pane.load()
        await pane.loading?.value
        #expect(pane.workSaid.isHidden, "the refusal outlived the groups asked again: \(pane.text)")
    }

    /// A failed load dims the group, its last answer kept, and says why under it at full strength.
    @Test func aFailedLoadDimsTheGroupNotWhatItSays() async throws {
        let desk = try Desk(AccountPaneTests.goldens)
        let (pane, window) = try await AccountPaneTests.signedIn(desk)
        defer { window.orderOut(nil) }
        await desk.answer("GET /v1/me/preferences", status: 502)
        pane.load()
        await pane.loading?.value
        pane.layoutSubtreeIfNeeded()
        #expect(pane.workFrame.alphaValue == AccountPane.dimmed && pane.passkeyFrame.alphaValue == 1 && pane.workChoice.chosen == .chat)
        #expect(Self.said(pane) == "The control plane at 127.0.0.1:7979 answered with an error (502)." && pane.workSaid.alphaValue == 1 && !pane.workSaid.isDescendant(of: pane.workFrame))
        #expect(pane.workSaid.frame.minY >= pane.workFrame.frame.maxY, "said at \(pane.workSaid.frame), the group at \(pane.workFrame.frame)")
        try await desk.answer("preferences")
        pane.load()
        await pane.loading?.value
        #expect(pane.workFrame.alphaValue == 1 && pane.workSaid.isHidden)
    }

    /// A load asked before a click and answering after its save is not taken: the save's answer
    /// is newer, however soon after the load the click came.
    @Test func aLoadAskedBeforeAClickDoesNotUndoIt() async throws {
        let desk = try Desk(AccountPaneTests.goldens + ["preferences-set"])
        let (pane, window) = try await AccountPaneTests.signedIn(desk)
        defer { window.orderOut(nil) }
        await desk.hold("GET /v1/me/preferences", answering: try Exchange("preferences"))
        pane.load()
        try Self.click(.both, in: pane)
        await pane.acting?.value
        await desk.arrived(during: pane.loading)
        await desk.release()
        await pane.loading?.value
        #expect(pane.workChoice.chosen == .both, "the load asked before the click took it back: \(pane.text)")
    }

    /// Another person signed in meanwhile has their own row: the save under way for the one before
    /// neither holds their segments nor lands in them.
    @Test func aSaveForThePersonBeforeIsNotTheNextPersons() async throws {
        let desk = try Desk(AccountPaneTests.goldens + ["preferences-set"])
        let (pane, window) = try await AccountPaneTests.signedIn(desk)
        defer { window.orderOut(nil) }
        await desk.hold(Self.put)
        try Self.click(.both, in: pane)
        await desk.arrived(during: pane.acting)
        let saving = pane.acting
        await desk.answer(try Exchange("preferences").altered(at: ["session_form"], to: "terminal"))
        let ana = Whoami(fde: "ana", name: "ana", displayName: "Ana", role: .known(.member), capabilities: [])
        pane.flow.show(SignedIn(controlPlane: AccountFlowTests.plane, fde: "ana", until: Date(timeIntervalSinceNow: 3600), whoami: .success(ana)))
        await pane.loading?.value
        #expect(pane.workChoice.chosen == .terminal && pane.workChoice.isEnabled, "the save before held Ana's row: \(pane.text)")
        await desk.release()
        await saving?.value
        #expect(pane.workChoice.chosen == .terminal && pane.workSaid.isHidden, "the save before landed in Ana's row: \(pane.text)")
    }

    /// A value the app does not know is shown as none chosen, and is not sent over by loads until
    /// the person chooses.
    @Test func anUnknownValueIsNoneChosenUntilThePersonChooses() async throws {
        let desk = try Desk(AccountPaneTests.goldens)
        try await Self.keep("pair", on: desk)
        let (pane, window) = try await AccountPaneTests.signedIn(desk)
        defer { window.orderOut(nil) }
        #expect(pane.workChoice.chosen == nil && pane.workChoice.isEnabled && pane.text.hasSuffix("How you work"), "\(pane.text)")
        pane.load()
        await pane.loading?.value
        let loaded = await Self.saves(desk)
        #expect(loaded == 0, "a load sent the server's choice back")
        try await Self.keep("terminal", on: desk)
        try Self.click(.terminal, in: pane)
        await pane.acting?.value
        let saves = await Self.saves(desk)
        #expect(saves == 1 && pane.workChoice.chosen == .terminal)
    }

    /// The New session panel `view` opens on dock, its words, then closed.
    static func offered(in view: WorkspacesView) async throws -> [String] {
        let panel = try await NewSessionPanelTests.open("dock", in: view)
        defer { panel.close() }
        return panel.view.words
    }

    /// New session offers the choice made in Account the next time it opens, with no restart:
    /// Terminal as shipped, Both a Form, Chat no Shell.
    @Test func newSessionOffersTheChoiceTheNextTimeItOpens() async throws {
        let desk = try Desk(AccountPaneTests.goldens + ["projects", "workspaces-three", "workspace-agents-dock-quick", "workspace-agents-dock"])
        try await Self.keep("terminal", on: desk)
        let (pane, accountWindow) = try await AccountPaneTests.signedIn(desk)
        defer { accountWindow.orderOut(nil) }
        let (view, window) = try WorkspacesViewTests.view(desk)
        defer { window.orderOut(nil) }
        view.project.list.pointer = { nil }
        view.newSession.view.pointer = { nil }
        view.newSession.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        view.shown()
        try #require(await RunnerTabTests.until { !view.busy && view.text.contains("dock") }, "nothing listed: \(view.text)")
        let terminal = try await Self.offered(in: view)
        #expect(!terminal.contains(NewSessionWords.form) && terminal.contains(NewSessionWords.shell), "offered \(terminal)")
        try await Self.keep("both", on: desk)
        try Self.click(.both, in: pane)
        await pane.acting?.value
        let both = try await Self.offered(in: view)
        #expect(both.contains(NewSessionWords.form) && both.contains(NewSessionWords.shell), "offered \(both)")
        try await Self.keep("chat", on: desk)
        try Self.click(.chat, in: pane)
        await pane.acting?.value
        let chat = try await Self.offered(in: view)
        #expect(!chat.contains(NewSessionWords.form) && !chat.contains(NewSessionWords.shell) && chat.contains("Claude Code"), "offered \(chat)")
    }
}
