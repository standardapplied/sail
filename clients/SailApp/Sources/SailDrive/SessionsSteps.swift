import AppKit
import Foundation
import SailAPI
import SailKitTestSupport
import SailShell

extension Driver {
    /// The sessions run's steps: what the chat server lists and holds of the person's sessions, the
    /// tabs a sweep adopts, the empty card a landing says, the bar's workspace menu of a new chat and
    /// the strip's + New session.
    func performSessions(_ step: Step) async -> (Bool, String)? {
        let desk = GoldenDesk.chats.desk, bench = shell.thisMac
        if let workspaces = step.sessionsListed {
            desk.lists(workspaces)
            return (true, "harbor lists \(workspaces)")
        }
        if let held = step.sessionsHeld {
            if held { desk.holdListings() } else { desk.answerListings() }
            return (true, held ? "the sessions listings are held" : "the sessions listings answered")
        }
        if let workspace = step.chatElsewhere {
            let opened = try? await desk.send(HTTPRequest(method: .post, path: "/v1/projects/harbor/workspaces/\(workspace)/chats"))
            return (opened?.status == 201, "another client opened \(desk.chats.last ?? "nothing") in \(workspace)")
        }
        if let refusal = step.chatRefuses, refusal.count == 2, let call = Self.calls[refusal[0]] {
            desk.refuse(call, as: refusal[1])
            return (true, "the next \(refusal[0]) is refused as \(refusal[1])")
        }
        if let mark = step.adoptedLast {
            let model = { bench.model }, newest = desk.chats.last
            let last = { model().tabs.last.map { tab in (holds: tab.layout.leaves.contains { model().panes[$0]?.session == newest }, mark: "\(model().mark(of: tab.id))") } }
            let adopted = await waitUntil(step.seconds ?? 10) { last()?.holds == true && last()?.mark == mark }
            return (adopted, "the last of \(model().tabs.count) tabs \(last()?.holds == true ? "holds" : "does not hold") \(newest ?? "no chat"), marked \(last()?.mark ?? "nothing"), \(mark) wanted")
        }
        if let words = step.emptySays {
            let said = { bench.emptyCard.map { [$0.words] + ($0.button.map { [$0.title] } ?? []) } ?? [] }
            let unsaid = step.chatSaysNot ?? []
            let says = await waitUntil(step.seconds ?? 10) {
                said().count == words.count && zip(said(), words).allSatisfy { $0.contains($1) } && !unsaid.contains { word in said().contains { $0.contains(word) } }
            }
            return (says, "the empty card says \(said()), \(words) wanted without \(unsaid)")
        }
        if step.emptyPress == true {
            guard let button = bench.emptyCard?.button else { return (false, "the empty card offers no button") }
            let title = button.title
            let clicked = await click(button, at: NSPoint(x: button.bounds.midX, y: button.bounds.midY))
            return (clicked, "\(clicked ? "clicked" : "could not click") \(title)")
        }
        if let holds = step.composerHoldsKeys {
            let reached = await waitUntil(step.seconds ?? 10) { bench.chatHoldsKeys == holds }
            return (reached, "the composer \(bench.chatHoldsKeys ? "holds" : "does not hold") the keys; they are with \(whereKeysGo)")
        }
        if let name = step.barMenuShot {
            guard bench.barWorkspace != nil else { return (false, "no new chat's workspace menu on the bar") }
            return await framesInBothLooks(name) { file in
                guard await self.openBarWorkspaces() else { return }
                self.press("arrowDown", [])
                await self.drawnAndCommitted()
                await self.capture(.window(self.shell.window.windowNumber), to: file)
                self.press("escape", [])
            }
        }
        if let title = step.barChoose {
            let picker = bench.barPicker
            guard await openBarWorkspaces(), let row = picker.list.rows.first(where: { $0.content.title == title }) else {
                return (false, "the bar's workspace picker offers no \(title): \(picker.list.words)")
            }
            let clicked = await click(row, at: NSPoint(x: row.bounds.midX, y: row.bounds.midY))
            let shut = await waitUntil(step.seconds ?? 5) { !picker.isOpen }
            return (clicked && shut, "\(clicked ? "clicked" : "could not click") \(title); the bar's picker is \(shut ? "closed" : "open")")
        }
        if let cut = step.barCut {
            let read = { bench.barWorkspace.map { (cut: $0.cut, tip: $0.tip, title: $0.button.title) } }
            let reached = await waitUntil(step.seconds ?? 5) { read().map { $0.cut == cut && ($0.tip == (cut ? $0.title : nil)) } == true }
            let now = read()
            return (reached, now.map { "“\($0.title)” is \($0.cut ? "cut" : "whole"), its tooltip \($0.tip.map { "“\($0)”" } ?? "none")" } ?? "no workspace menu on the bar")
        }
        if let workspace = step.plusOpens {
            return await plusOpens(workspace, within: step.seconds ?? 10)
        }
        if let title = step.chatBannerPress {
            let pressed = await waitUntil(step.seconds ?? 10) { bench.pressChatBanner(title) }
            return (pressed, pressed ? "pressed \(title)" : "the chat in front's banner never offered \(title)")
        }
        if step.newestNotAdopted == true {
            await bench.sweeping?.value
            let newest = desk.chats.last, held = bench.model.panes.values.contains { $0.session == newest }
            return (!held, "\(newest ?? "no chat") is \(held ? "held by a tab again" : "held by no tab")")
        }
        if let rightToLeft = step.benchRightToLeft {
            Self.direct(bench, rightToLeft: rightToLeft)
            bench.layoutSubtreeIfNeeded()
            return (true, "the Sessions card is laid out \(rightToLeft ? "right to left" : "left to right")")
        }
        return nil
    }

    /// A chat's calls by the names a step gives them.
    private static let calls: [String: ChatDesk.Call] = ["open": .open, "send": .send, "interrupt": .interrupt, "end": .end, "answer": .answer, "mode": .mode]

    /// The strip's + clicked: New session comes to show `workspace`'s harnesses in a box hanging
    /// ``NewSessionPanel/gap`` under the +, reaching its middle, over the bar, inside the window and
    /// the card's sides and foot less the inset.
    private func plusOpens(_ workspace: String, within seconds: Double) async -> (Bool, String) {
        let bench = shell.thisMac, plus = bench.strip.add, panel = shell.workspaces.newSession
        guard let window = bench.window, !plus.isHiddenOrHasHiddenAncestor else { return (false, "no + shows on the strip") }
        _ = await click(plus, at: NSPoint(x: plus.bounds.midX, y: plus.bounds.midY))
        let fault = { () -> String? in
            guard panel.isOpen else { return "New session is closed" }
            let box = panel.popover.frame, anchor = window.convertToScreen(plus.convert(plus.bounds, to: nil))
            let card = NewSessionPanel.shows(bench, in: window).insetBy(dx: NewSessionPanel.inset - 0.5, dy: NewSessionPanel.inset - 0.5)
            let room = NSRect(x: card.minX, y: card.minY, width: card.width, height: window.frame.maxY - card.minY)
            guard panel.view.words.contains(where: { $0.contains(workspace) }) else { return "New session names \(panel.view.words.prefix(3)), not \(workspace)" }
            guard room.contains(box) else { return "the box \(box) leaves the window and the card's sides and foot less the inset \(room)" }
            let gap = Double(anchor.minY - box.maxY)
            guard abs(gap - NewSessionPanel.gap) <= 0.5, box.minX - 0.5 <= anchor.midX, anchor.midX <= box.maxX + 0.5 else {
                return "the box \(box) does not hang \(NewSessionPanel.gap) pt under the + at \(anchor) (a gap of \(gap) pt)"
            }
            return nil
        }
        let hangs = await waitUntil(seconds) { fault() == nil }
        return (hangs, fault() ?? "New session for \(workspace) hangs from the + at \(window.convertToScreen(plus.convert(plus.bounds, to: nil))): \(panel.popover.frame)")
    }

    /// The bar's workspace pop-up clicked: whether its picker opened under it.
    private func openBarWorkspaces() async -> Bool {
        let bench = shell.thisMac
        guard let button = bench.barWorkspace?.button, await click(button, at: NSPoint(x: button.bounds.midX, y: button.bounds.midY)) else { return false }
        return await waitUntil(2) { bench.barPicker.isOpen && bench.barPicker.anchor === button }
    }
}
