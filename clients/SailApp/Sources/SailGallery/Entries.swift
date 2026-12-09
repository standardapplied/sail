import AppKit
import Foundation
import SailAPI
import SailChat
import SailControls
import SailLook

/// The gallery's components, one entry each: a new component is one more entry here.
@MainActor
extension GalleryEntry {
    static let all: [GalleryEntry] = [threadRow, boardCard, inboxRow, askCard]

    /// The instant every specimen's times are said from.
    static let now = Date.distantFuture
    static let me = "ada"
    static let names = ["ada": "Ada", "grace": "Grace", "maxi": "Maximiliana Featherstonehaugh-Okonkwo of the Platform Reliability Guild"]
    static let wide = 440.0, narrow = 280.0

    static func name(_ id: String) -> String {
        names[id] ?? id
    }

    static func state(_ facts: ThreadState.Facts) -> ThreadState {
        ThreadState(facts, me: me, name: name)
    }


    static let threadRow = GalleryEntry(name: "thread-row", title: "Thread row", columns: 2, specimens: threadRows)

    static func threadRows(look: Look, mono: LabelFont) -> [Specimen] {
        func thread(_ title: String, author: String, text: String, ago: Double, unread: Bool, _ facts: ThreadState.Facts = .init()) -> TwoLineRow {
            let last = ChannelThread.Last(seq: 4, author: author, text: text, at: now.addingTimeInterval(-ago))
            let thread = ChannelThread(
                id: "t", channelID: "app", title: title, visibility: .known(.channel), owner: me, participants: [me], last: last, lastReadSeq: unread ? 3 : 4,
                computer: .init(kind: .known(.workspace), state: .known(.running)), createdAt: now
            )
            return .thread(thread, author: name(author), state: state(facts), now: now)
        }
        let read = thread("Ship the onboarding checklist and the welcome emails", author: "grace", text: "Pushed the copy changes, ready for a look.", ago: 240, unread: false)
        let unread = thread("Quarterly numbers for Acme", author: "grace", text: "Can you check the revenue line before Friday?", ago: 1_800, unread: true)
        let long = thread(
            "Migrate the billing service off the legacy queue and onto the new event stream without dropping a single invoice",
            author: "maxi", text: "I looked at every consumer of the old queue and there are three we did not know about, one of them in the reporting job.",
            ago: 90_000, unread: true, .init(askTo: "maxi")
        )
        let needsYou = thread("Deploy the docs site", author: "grace", text: "Claude wants to run a command.", ago: 30, unread: true, .init(turn: true, askTo: me, agent: true))
        return [
            row("rest", read, look: look, mono: mono),
            row("hover", read, look: look, mono: mono, pose: Pose(hovered: true)),
            row("chosen, the keys or not", read, look: look, mono: mono, pose: Pose(chosen: true, keys: true)),
            row("unread", unread, look: look, mono: mono),
            row("working", thread("Fix the flaky sign-in test", author: "ada", text: "Look at why it fails one run in ten.", ago: 60, unread: false, .init(turn: true, agent: true)), look: look, mono: mono),
            row("needs you", needsYou, look: look, mono: mono),
            row("needs you, hover", needsYou, look: look, mono: mono, pose: Pose(hovered: true)),
            row("waits on someone", thread("Rename the staging bucket", author: "grace", text: "Waiting on Grace to say yes.", ago: 600, unread: false, .init(needs: "grace", stage: .inProgress)), look: look, mono: mono),
            row("paused", thread("Nightly report", author: "ada", text: "Paused with the channel's agents.", ago: 7_200, unread: false, .init(turn: true, agent: true, agentsPaused: true)), look: look, mono: mono),
            row("done", thread("Write the release notes", author: "grace", text: "Merged.", ago: 172_800, unread: false, .init(stage: .done)), look: look, mono: mono),
            row("narrow, hover", unread, look: look, mono: mono, pose: Pose(width: narrow, hovered: true)),
            row("overflow", long, look: look, mono: mono),
            row("overflow, hover", long, look: look, mono: mono, pose: Pose(hovered: true)),
            row("right to left", unread, look: look, mono: mono, pose: Pose(rightToLeft: true)),
            row("right to left, hover", unread, look: look, mono: mono, pose: Pose(hovered: true, rightToLeft: true)),
            row("right to left, needs you, hover", needsYou, look: look, mono: mono, pose: Pose(hovered: true, rightToLeft: true)),
            row("right to left, working", thread("Fix the flaky sign-in test", author: "ada", text: "Look at why it fails one run in ten.", ago: 60, unread: false, .init(turn: true, agent: true)), look: look, mono: mono, pose: Pose(rightToLeft: true)),
        ]
    }

    /// `view` laid out right to left: a list makes its row's content again each time it fills the
    /// row, after the gallery has turned the views it holds around, and its row's actions with it,
    /// which are turned once the row stands.
    static func directed(_ view: NSView) -> NSView {
        Gallery.direct(view)
        return view
    }

    /// A list of one two-line row on the surface, `width` wide, put under the pointer, chosen, or
    /// chosen with the list holding the keys; its actions those of a thread's row, over its end.
    static func row(
        _ label: String, _ shows: TwoLineRow, look: Look, mono: LabelFont, actions: [SailList.Action]? = nil, pose: Pose = Pose()
    ) -> Specimen {
        let list = SailList(rowStyle: .list, look: look, mono: mono)
        list.actionsOver = \.surface
        let made = actions ?? [SailList.Action("Copy Link", onRow: false) {}, SailList.Action("Mark as Unread", onRow: false) {}]
        let item = TwoLineRowCell.item(id: "row", shows, look: look, actions: made)
        list.entries = [.item(pose.rightToLeft ? SailList.Item(id: item.id, name: item.name, voice: item.voice, content: directed(item.content), actions: made) : item)]
        let size = NSSize(width: pose.width ?? wide, height: Double(list.rect(ofRow: 0).maxY))
        list.frame = NSRect(origin: .zero, size: size)
        _ = list.rowView(atRow: 0, makeIfNecessary: true)
        return Specimen(label: label, view: list, size: size, rightToLeft: pose.rightToLeft) { window in
            if pose.keys { window.makeFirstResponder(list) }
            if pose.chosen { list.choose("row") }
            if pose.rightToLeft { Gallery.direct(list) }
            list.layoutSubtreeIfNeeded()
            if pose.hovered, let row = list.rowView(atRow: 0, makeIfNecessary: true) { Hover.put(over: row, true) }
        }
    }


    static let boardCard = GalleryEntry(name: "board-card", title: "Board card", columns: 3, specimens: boardCards)

    static func boardCards(look: Look, mono _: LabelFont) -> [Specimen] {
        let unclaimed = BoardCardFacts(title: "Ship the onboarding checklist", claimant: nil, state: .quiet)
        let claimed = BoardCardFacts(title: "Quarterly numbers for Acme", claimant: "Grace", state: .quiet)
        let long = BoardCardFacts(
            title: "Migrate the billing service off the legacy queue and onto the new event stream without dropping a single invoice on the way",
            claimant: "Codex, for Maximiliana Featherstonehaugh-Okonkwo of the Platform Reliability Guild", state: state(.init(needs: "maxi"))
        )
        return [
            card("rest, unclaimed", unclaimed, look: look),
            card("hover", unclaimed, look: look) { Hover.put(over: $0, true) },
            card("pressed", unclaimed, look: look) {
                Hover.put(over: $0, true)
                $0.highlight(true)
            },
            card("chosen, the keys", claimed, look: look) { $0.chosen = true },
            card("disabled, its move pending", claimed, look: look) { $0.isEnabled = false },
            card("claimed", claimed, look: look),
            card("working", BoardCardFacts(title: "Fix the flaky sign-in test", claimant: "Claude, for Ada", state: state(.init(turn: true, agent: true))), look: look),
            card("needs you", BoardCardFacts(title: "Deploy the docs site", claimant: "Claude, for Ada", state: state(.init(turn: true, askTo: me, agent: true))), look: look),
            card("waits on someone", BoardCardFacts(title: "Rename the staging bucket", claimant: "Grace", state: state(.init(needs: "grace"))), look: look),
            card("paused", BoardCardFacts(title: "Nightly report", claimant: "Claude, for Ada", state: state(.init(turn: true, agent: true, agentsPaused: true))), look: look),
            card("done", BoardCardFacts(title: "Write the release notes", claimant: "Grace", state: state(.init(stage: .done))), look: look),
            card("narrow", long, look: look, width: 180),
            card("overflow", long, look: look),
            card("right to left", BoardCardFacts(title: "Fix the flaky sign-in test", claimant: "Claude, for Ada", state: state(.init(turn: true, agent: true))), look: look, rightToLeft: true),
        ]
    }

    static func card(_ label: String, _ facts: BoardCardFacts, look: Look, width: Double = 260, rightToLeft: Bool = false, put: @escaping @MainActor (BoardCard) -> Void = { _ in }) -> Specimen {
        let card = BoardCard(facts, look: look, target: nil, action: nil)
        put(card)
        return Specimen(label: label, view: card, size: NSSize(width: width, height: card.height(at: width)), rightToLeft: rightToLeft)
    }


    static let inboxRow = GalleryEntry(name: "inbox-row", title: "Inbox row", columns: 2, specimens: inboxRows)

    static func inboxRows(look: Look, mono: LabelFont) -> [Specimen] {
        let permission = CardButton.offered(.permission, always: false)
        func item(_ kind: InboxKind, _ text: String, channel: String = "app", ago: String = "4 min ago", snoozed: TwoLineRow.Snoozed? = nil) -> TwoLineRow {
            .inbox(kind, text: text, channel: channel, ago: ago, snoozed: snoozed)
        }
        func actions(_ answers: [CardButton]) -> [SailList.Action] {
            InboxRow.actions(answers: answers, answer: { _ in }, snooze: { _ in }, done: {})
        }
        let ask = item(.ask, "Claude, for Ada, wants to run npm run deploy in the docs workspace")
        let long = item(
            .approval, "Codex, for Maximiliana Featherstonehaugh-Okonkwo, wants to merge the billing migration to main and deploy it to every region tonight",
            channel: "billing-and-invoicing-platform-team"
        )
        return [
            row("rest, an ask", ask, look: look, mono: mono, actions: actions(permission)),
            row("hover", ask, look: look, mono: mono, actions: actions(permission), pose: Pose(hovered: true)),
            row("chosen", ask, look: look, mono: mono, actions: actions(permission), pose: Pose(chosen: true)),
            row("chosen, the keys", ask, look: look, mono: mono, actions: actions(permission), pose: Pose(chosen: true, keys: true)),
            row("approval", item(.approval, "Claude, for Grace, wants to deploy to production", ago: "12 min ago"), look: look, mono: mono, actions: actions(permission)),
            row("limit", item(.limit, "Claude reached the $10 limit of Nightly report", channel: "finance", ago: "1 h ago"), look: look, mono: mono, actions: actions([]), pose: Pose(hovered: true)),
            row("review", item(.review, "Grace asked you to review the onboarding checklist", ago: "2 h ago"), look: look, mono: mono, actions: actions([])),
            row("mention", item(.mention, "Grace: @Ada can you look at the numbers?", channel: "acme", ago: "1 d ago"), look: look, mono: mono, actions: actions([])),
            row("snoozed until the next reply", item(.mention, "Grace: @Ada can you look at the numbers?", channel: "acme", ago: "1 d ago", snoozed: .nextReply), look: look, mono: mono, actions: actions([])),
            row("snoozed until a time", item(.review, "Grace asked you to review the onboarding checklist", ago: "2 h ago", snoozed: .until("tomorrow at 9:00")), look: look, mono: mono, actions: actions([])),
            row("narrow, hover", ask, look: look, mono: mono, actions: actions(permission), pose: Pose(width: narrow, hovered: true)),
            row("overflow", long, look: look, mono: mono, actions: actions(permission)),
            row("overflow, hover", long, look: look, mono: mono, actions: actions(permission), pose: Pose(hovered: true)),
            row("right to left", ask, look: look, mono: mono, actions: actions(permission), pose: Pose(rightToLeft: true)),
            row("right to left, hover", ask, look: look, mono: mono, actions: actions(permission), pose: Pose(hovered: true, rightToLeft: true)),
        ]
    }


    static let askCard = GalleryEntry(name: "ask-card", title: "Agent ask card", columns: 2, specimens: askCards)

    static func askCards(look: Look, mono: LabelFont) -> [Specimen] {
        let permission = AskFacts(
            about: "Claude, for Ada · wants to run a command", question: "Run npm run deploy in docs?", buttons: CardButton.offered(.permission, always: true), state: .open
        )
        let question = AskFacts(
            about: "Claude, for Ada · has a question", question: "Which region should the staging bucket move to?\nShould the old bucket be kept for a week?",
            buttons: CardButton.offered(.question, always: false), state: .open
        )
        let plan = AskFacts(
            about: "Codex, for Ada · has a plan", question: "Move the three consumers to the event stream one at a time, behind a flag, then delete the queue.",
            buttons: CardButton.offered(.plan, always: false), state: .open
        )
        let long = AskFacts(
            about: "Codex, for Maximiliana Featherstonehaugh-Okonkwo of the Platform Reliability Guild · wants to edit a file outside its workspace",
            question: "Write the new consumer configuration to /etc/billing/consumers.d/reporting-job-with-a-very-long-name.conf, replacing the one the reporting job reads at start, and restart the job so it picks up the change?",
            buttons: CardButton.offered(.permission, always: true), state: .open
        )
        func first(_ card: AskCard) -> SailButton? {
            card.buttons.first
        }
        return [
            ask("open, a permission", permission, look: look, mono: mono),
            ask("hover", permission, look: look, mono: mono) { first($0).map { Hover.put(over: $0, true) } },
            ask("pressed", permission, look: look, mono: mono) {
                guard let button = first($0) else { return }
                Hover.put(over: button, true)
                button.highlight(true)
            },
            ask("focus", permission, look: look, mono: mono) { first($0)?.holdsKeys = true },
            ask("sending, the others disabled", permission, look: look, mono: mono) { $0.show(.sending(.allow)) },
            ask("open, a question", question, look: look, mono: mono),
            ask("open, a plan", plan, look: look, mono: mono),
            ask("answered", permission, look: look, mono: mono) { $0.show(.answered("Ada allowed it.")) },
            ask("withdrawn", permission, look: look, mono: mono) { $0.show(.withdrawn("Claude stopped before it was answered.")) },
            ask("narrow", permission, look: look, mono: mono, pose: Pose(width: 260)),
            ask("overflow", long, look: look, mono: mono),
            ask("right to left", permission, look: look, mono: mono, pose: Pose(rightToLeft: true)),
        ]
    }

    static func ask(
        _ label: String, _ facts: AskFacts, look: Look, mono: LabelFont, pose: Pose = Pose(), put: @escaping @MainActor (AskCard) -> Void = { _ in }
    ) -> Specimen {
        let card = AskCard(facts, look: look, mono: mono) { _ in }
        put(card)
        let width = pose.width ?? 420
        return Specimen(label: label, view: card, size: NSSize(width: width, height: card.height(at: width)), rightToLeft: pose.rightToLeft)
    }
}

/// How a specimen is shown: its width where it is not its kind's own, under the pointer, chosen,
/// with the keys, right to left.
struct Pose {
    var width: Double?
    var hovered = false
    var chosen = false
    var keys = false
    var rightToLeft = false
}
