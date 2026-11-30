import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// New session follows how the person works (4k): Chat lists the harnesses that chat and no Shell,
/// Both a Form for each harness that opens both ways, Terminal as shipped.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct NewSessionChatTests {
    static func preferring(_ form: String) throws -> Exchange {
        try Exchange("preferences").altered(at: ["session_form"], to: form)
    }

    static func opened(_ form: String, agents: Exchange? = nil) async throws -> (WorkspacesView, KeyWindow, NewSessionPanel) {
        let (view, window, _) = try await NewSessionPanelTests.listed([], also: [try agents ?? Exchange("workspace-agents-dock"), try Self.preferring(form)])
        let panel = try await NewSessionPanelTests.open("dock", in: view)
        return (view, window, panel)
    }

    /// Scenario 10's other half and invariant 6: a Chat person sees Claude Code in its chat modes
    /// and no Shell; Codex, which does not chat, is not listed; starting opens a chat.
    @Test func aChatPersonIsOfferedChatsAlone() async throws {
        let (view, window, panel) = try await Self.opened("chat")
        defer { window.orderOut(nil) }
        let words = panel.view.words
        #expect(words.contains("Claude Code") && !words.contains("Codex") && !words.contains(NewSessionWords.shell), "offered \(words)")
        #expect(view.preference == .chat)
        var started: [AgentStart?] = []
        view.onStart = { start, _, _ in started.append(start) }
        try NewSessionPanelTests.press(panel.view.primary)
        #expect(started.first??.form == .chat && started.first??.mode == "default")
    }

    /// Someone else signed in is offered terminals until the server says how they work: the last
    /// person's way of working is not theirs.
    @Test func anotherPersonIsOfferedTerminalsUntilTheServerSays() async throws {
        let (view, window, _) = try await Self.opened("chat")
        defer { window.orderOut(nil) }
        #expect(view.preference == .chat)
        view.person = WorkspacesModel.Person(handle: "dana", admin: false, confirmed: true, controlPlane: view.person.controlPlane)
        #expect(view.preference == .terminal, "the last person's way of working was kept for another")
    }

    /// Both: the harness that opens both ways has a Form, Chat and Terminal as segments (4k), its
    /// first form chosen; a click on Chat offers the chat modes and starts a chat.
    @Test func bothOffersAFormForEachHarness() async throws {
        let (view, window, panel) = try await Self.opened("both")
        defer { window.orderOut(nil) }
        #expect(panel.view.words.contains(NewSessionWords.form) && panel.view.words.contains(NewSessionWords.shell), "offered \(panel.view.words)")
        let form = try #require(panel.view.formSwitch)
        #expect(form.choices == [.chat, .terminal] && form.chosen == .terminal && form.frame.height == ButtonSize.small.height, "the Form line reads \(form.choices)")
        let chat = form.rects[0]
        form.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: NSPoint(x: chat.midX, y: chat.midY), in: form))
        form.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: NSPoint(x: chat.midX, y: chat.midY), in: form))
        #expect(panel.view.formSwitch?.chosen == .chat && panel.view.formSwitch !== form, "the panel did not choose Chat")
        var started: [AgentStart?] = []
        view.onStart = { start, _, _ in started.append(start) }
        try NewSessionPanelTests.press(panel.view.primary)
        #expect(started.first??.form == .chat)
    }

    /// Terminal: as shipped, no Form, the Shell listed.
    @Test func terminalIsAsShipped() async throws {
        let (_, window, panel) = try await Self.opened("terminal")
        defer { window.orderOut(nil) }
        #expect(!panel.view.words.contains(NewSessionWords.form) && panel.view.words.contains(NewSessionWords.shell))
    }

    /// A Chat person where no harness chats is told so in one line, and offered nothing to start.
    @Test func aChatPersonWhereNothingChatsIsToldSo() async throws {
        let dock = try Exchange("workspace-agents-dock")
        let body = try JSONSerialization.jsonObject(with: dock.body) as? [String: Any]
        let codex = (body?["offered"] as? [[String: Any]])?.filter { $0["harness"] as? String == "codex" } ?? []
        let (_, window, panel) = try await Self.opened("chat", agents: try dock.altered(at: ["offered"], to: codex))
        defer { window.orderOut(nil) }
        #expect(panel.view.words.contains(NewSessionWords.noChat), "said \(panel.view.words)")
        #expect(panel.view.primary == nil)
    }
}
