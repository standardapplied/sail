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

    /// The owner (2 Dec): the Form segments, the Mode pop-up and the Sign in pop-up each span their
    /// column, from where the controls start to the box's trailing padding, whatever their words;
    /// a pop-up's words then start at its leading padding and its chevron ends at its trailing one,
    /// Mode's words under it at the column's start, in both looks, left to right and right to left.
    @Test func formModeAndSignInSpanTheirColumn() async throws {
        for look in [Look.light, .dark] {
            for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
                let (view, window, _) = try await NewSessionPanelTests.listed([], also: [try Exchange("workspace-agents-dock"), try Self.preferring("both")], look: look)
                defer { window.orderOut(nil) }
                for each in [view.project] + WorkspacesViewTests.found(NSView.self, in: view.project) {
                    each.userInterfaceLayoutDirection = direction
                }
                view.project.list.reloadData()
                let panel = try await NewSessionPanelTests.open("dock", in: view), box = panel.view
                let at = "\(look == .light ? "light" : "dark") \(direction == .rightToLeft ? "right to left" : "left to right")"
                let form = try #require(box.formSwitch, "\(at): no Form"), mode = try #require(box.modes, "\(at): no Mode pop-up"), signIn = try #require(box.signIn, "\(at): no Sign in")
                let edge = Look.hairline + NewSessionView.padding, width = Double(box.bounds.width)
                let start = edge + NewSessionView.labelWidth + 10, end = width - edge
                func column(_ rect: NSRect) -> (Double, Double) {
                    direction == .rightToLeft ? (width - Double(rect.maxX), width - Double(rect.minX)) : (Double(rect.minX), Double(rect.maxX))
                }
                let boxes = [form.frame, mode.frame.insetBy(dx: Look.controlRoom, dy: Look.controlRoom), signIn.frame.insetBy(dx: Look.controlRoom, dy: Look.controlRoom)].map(column)
                #expect(boxes.allSatisfy { abs($0.0 - start) < 0.5 && abs($0.1 - end) < 0.5 }, "\(at): Form, Mode and Sign in span \(boxes), not \(start) to \(end)")
                for button in [mode, signIn] {
                    let (_, words, chevron) = button.arrangement(), inner = button.frame.insetBy(dx: Look.controlRoom, dy: Look.controlRoom), inset = ButtonSize.small.padding + Look.hairline
                    let shown = (column(words.offsetBy(dx: button.frame.minX, dy: 0)), chevron.map { column($0.offsetBy(dx: button.frame.minX, dy: 0)) })
                    #expect(abs(shown.0.0 - column(inner).0 - inset) < 1 && shown.1.map { abs(column(inner).1 - $0.1 - inset) < 1 } == true,
                            "\(at): \(button.title)'s words stand at \(shown.0), its chevron at \(String(describing: shown.1)), in \(column(inner))")
                }
                let about = try #require(WorkspacesViewTests.found(NSTextField.self, in: box).first { $0.frame.minY > mode.frame.maxY - Look.controlRoom && $0.frame.maxY < signIn.frame.minY + Look.controlRoom }, "\(at): no words under Mode")
                #expect(abs(column(about.frame).0 - start) < 0.5, "\(at): Mode's words start at \(column(about.frame).0), not the column's \(start)")
            }
        }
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
