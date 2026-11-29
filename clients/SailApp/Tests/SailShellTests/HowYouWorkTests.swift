import AppKit
import Foundation
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// A server keeping the person's How you work as the server does: what a PUT keeps, every GET
/// after it answers. A PUT can be held until its gate opens, or refused as `refusing` says, keeping
/// nothing; every other route is `rest`'s.
actor KeptPreferences: Transport {
    private let rest: any Transport
    private(set) var form: String
    /// What each PUT sent, in order.
    private(set) var sent: [String] = []
    private var refusing: Exchange?
    private var held: (gate: Gate, arrived: Gate)?

    init(_ form: String, rest: any Transport) {
        self.form = form
        self.rest = rest
    }

    /// From now on a PUT is answered as `exchange` says, keeping nothing; nil, kept again.
    func refuse(_ exchange: Exchange?) {
        refusing = exchange
    }

    /// The next PUT waits until the first gate opens; the second opens as it arrives.
    func hold() -> (gate: Gate, arrived: Gate) {
        let made = (gate: Gate(), arrived: Gate())
        held = made
        return made
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        guard request.path == "/v1/me/preferences" else { return try await rest.send(request) }
        if request.method == .put {
            let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let chosen = body?["session_form"] as? String ?? ""
            sent.append(chosen)
            if let held {
                self.held = nil
                held.arrived.open()
                await held.gate.wait()
            }
            if let refusing { return HTTPResponse(status: refusing.status, headers: refusing.headers, body: refusing.body) }
            form = chosen
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"schema_version": 1, "session_form": "\#(form)"}"#.utf8))
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await rest.open(request)
    }
}

/// Account ▸ How you work (4l): one row in the pane's own grammar, Chat, Terminal and Both as the
/// shared segments, the server's choice chosen, kept by `/v1/me/preferences`, a failed save put
/// back and said in one line; New session offers the new choice the next time it opens.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct HowYouWorkTests {
    init() {
        ExitWatch.install()
    }

    static let recorded = ["projects", "workspaces-three", "workspace-agents-dock", "whoami", "passkeys", "agents", "logins-no-default"]

    static func kept(_ form: String) throws -> KeptPreferences {
        KeptPreferences(form, rest: RecordedServer(try recorded.map { try Exchange($0) }))
    }

    /// A click on `form`'s segment, as a person makes it.
    static func click(_ form: FormPreference, in pane: AccountPane) throws {
        let segments = pane.workChoice, index = try #require(segments.choices.firstIndex(of: form))
        let at = segments.rects[index]
        segments.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: NSPoint(x: at.midX, y: at.midY), in: segments))
    }

    /// The row is named How you work and says nothing else, its title in the row's middle; the
    /// segments stand at its trailing edge, Chat, Terminal and Both, the server's choice chosen, in
    /// the pane's look.
    @Test(arguments: [Look.light, .dark])
    func theRowIsTheServersChoiceInSegments(_ look: Look) async throws {
        let (pane, window) = try await AccountPaneTests.signedIn(try Self.kept("chat"), look: look)
        defer { window.orderOut(nil) }
        let row = pane.workRow, segments = pane.workChoice
        #expect(row.title.stringValue == "How you work" && row.detail.stringValue.isEmpty && row.superview === pane.workFrame)
        #expect(segments.choices == [.chat, .terminal, .both] && segments.chosen == .chat && segments.isEnabled && segments.look == look)
        let box = segments.convert(segments.bounds, to: pane.workFrame), title = row.convert(row.title.frame, to: pane.workFrame)
        let edge = row.convert(row.bounds, to: pane.workFrame).maxX
        #expect(segments.superview === pane.workFrame && box.height == ButtonSize.small.height && abs(box.maxX - edge) < 0.5, "the segments at \(box), the row ends at \(edge)")
        #expect(abs(title.midY - box.midY) < 1 && abs(title.midY - pane.workFrame.bounds.midY) < 1, "the title at \(title), the segments at \(box), in \(pane.workFrame.bounds)")
        #expect(pane.text.hasSuffix("How you work · Chat"), "\(pane.text)")
    }

    /// A click keeps the choice: shown while it is saved, no other taken meanwhile, then the
    /// server's answer shown.
    @Test func aClickKeepsTheChoice() async throws {
        let server = try Self.kept("chat")
        let (pane, window) = try await AccountPaneTests.signedIn(server)
        defer { window.orderOut(nil) }
        let held = await server.hold()
        try Self.click(.both, in: pane)
        await held.arrived.wait(during: pane.acting)
        #expect(pane.workChoice.chosen == .both && !pane.workChoice.isEnabled, "the choice is not shown while it is saved")
        try Self.click(.terminal, in: pane)
        held.gate.open()
        await pane.acting?.value
        let sent = await server.sent
        #expect(sent == ["both"] && pane.workChoice.chosen == .both && pane.workChoice.isEnabled && pane.workRow.detail.stringValue.isEmpty)
        #expect(pane.text.hasSuffix("How you work · Both"), "\(pane.text)")
    }

    /// A refused or failed save puts the server's choice back and says why in one line, in the
    /// warning ink, until the next choice.
    @Test func aFailedSavePutsTheChoiceBackAndSaysWhy() async throws {
        let server = try Self.kept("chat")
        let (pane, window) = try await AccountPaneTests.signedIn(server)
        defer { window.orderOut(nil) }
        let refusal = try Exchange("refusal-invalid-request-preferences-value")
        await server.refuse(refusal)
        try Self.click(.both, in: pane)
        await pane.acting?.value
        let detail = pane.workRow.detail
        #expect(pane.workChoice.chosen == .chat && pane.workChoice.isEnabled && detail.stringValue == "session_form is chat, terminal or both.", "\(pane.text)")
        #expect(detail.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(Tint(pane.look.warning)))
        await server.refuse(Exchange(method: "PUT", path: "/v1/me/preferences", status: 502, body: Data()))
        try Self.click(.terminal, in: pane)
        await pane.acting?.value
        #expect(pane.workChoice.chosen == .chat && pane.workRow.detail.stringValue == "The control plane at 127.0.0.1:7979 answered with an error (502).", "\(pane.text)")
        await server.refuse(nil)
        try Self.click(.terminal, in: pane)
        await pane.acting?.value
        let kept = await server.form
        #expect(pane.workChoice.chosen == .terminal && pane.workRow.detail.stringValue.isEmpty && kept == "terminal")
    }

    /// A value the app does not know is shown as none chosen, and is not sent over by loads until
    /// the person chooses.
    @Test func anUnknownValueIsNoneChosenUntilThePersonChooses() async throws {
        let server = try Self.kept("pair")
        let (pane, window) = try await AccountPaneTests.signedIn(server)
        defer { window.orderOut(nil) }
        #expect(pane.workChoice.chosen == nil && pane.workChoice.isEnabled && pane.text.hasSuffix("How you work"), "\(pane.text)")
        pane.load()
        await pane.loading?.value
        let (loaded, kept) = (await server.sent, await server.form)
        #expect(loaded.isEmpty && kept == "pair", "a load sent \(loaded) over the server's \(kept)")
        try Self.click(.terminal, in: pane)
        await pane.acting?.value
        let sent = await server.sent
        #expect(sent == ["terminal"] && pane.workChoice.chosen == .terminal)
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
        let server = try Self.kept("terminal")
        let (pane, accountWindow) = try await AccountPaneTests.signedIn(server)
        defer { accountWindow.orderOut(nil) }
        let (view, window) = try WorkspacesViewTests.view(server)
        defer { window.orderOut(nil) }
        view.project.list.pointer = { nil }
        view.newSession.view.pointer = { nil }
        view.newSession.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        view.shown()
        try #require(await RunnerTabTests.until { !view.busy && view.text.contains("dock") }, "nothing listed: \(view.text)")
        let terminal = try await Self.offered(in: view)
        #expect(!terminal.contains(NewSessionWords.form) && terminal.contains(NewSessionWords.shell), "offered \(terminal)")
        try Self.click(.both, in: pane)
        await pane.acting?.value
        let both = try await Self.offered(in: view)
        #expect(both.contains(NewSessionWords.form) && both.contains(NewSessionWords.shell), "offered \(both)")
        try Self.click(.chat, in: pane)
        await pane.acting?.value
        let chat = try await Self.offered(in: view)
        #expect(!chat.contains(NewSessionWords.form) && !chat.contains(NewSessionWords.shell) && chat.contains("Claude Code"), "offered \(chat)")
    }
}
