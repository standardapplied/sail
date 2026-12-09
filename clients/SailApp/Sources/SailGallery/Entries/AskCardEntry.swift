import AppKit
import SailChat
import SailControls
import SailLook

/// The agent's ask card: each kind of ask, open, sending and closed.
@MainActor
extension GalleryEntry {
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
