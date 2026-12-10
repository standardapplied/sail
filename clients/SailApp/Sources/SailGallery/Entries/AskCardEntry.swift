import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook

/// The agent's ask card: each kind of ask (a permission, a plan, a question of one choice, of
/// several, of the person's own words, of two questions), open, chosen, sending and closed.
@MainActor
extension GalleryEntry {
    static let askCard = GalleryEntry(name: "ask-card", title: "Agent ask card", columns: 2, specimens: askCards)

    static let permission = AskFacts(
        about: "Claude, for Ada · wants to run a command", body: .words("Run npm run deploy in docs?"), buttons: CardButton.offered(.permission, always: true), state: .open
    )
    static let region = ChatItem.Asked(question: "Which region should the staging bucket move to?", choices: [
        .init(label: "eu-west-1", about: "Ireland, beside the production bucket"), .init(label: "eu-central-1", about: "Frankfurt"), .init(label: "us-east-1"),
    ])
    static let checks = ChatItem.Asked(question: "Which checks should run before it merges?", header: "Checks", choices: [
        .init(label: "Unit tests"), .init(label: "Integration tests", about: "About twelve minutes"), .init(label: "Lint"),
    ], multiSelect: true)
    static let own = ChatItem.Asked(question: "What should the new bucket be called?", choices: [])

    static func asking(_ questions: [ChatItem.Asked], about: String = "Claude, for Ada · has a question") -> AskFacts {
        AskFacts(about: about, body: .questions(questions), buttons: CardButton.offered(.question, always: false), state: .open)
    }

    static func askCards(look: Look, mono: LabelFont) -> [Specimen] {
        let plan = AskFacts(
            about: "Codex, for Ada · has a plan", body: .words("Move the three consumers to the event stream one at a time, behind a flag, then delete the queue."),
            buttons: CardButton.offered(.plan, always: false), state: .open
        )
        let long = AskFacts(
            about: "Codex, for Maximiliana Featherstonehaugh-Okonkwo of the Platform Reliability Guild · wants to edit a file outside its workspace",
            body: .words("Write the new consumer configuration to /etc/billing/consumers.d/reporting-job-with-a-very-long-name.conf, replacing the one the reporting job reads at start, and restart the job so it picks up the change?"),
            buttons: CardButton.offered(.permission, always: true), state: .open
        )
        func card(_ label: String, _ facts: AskFacts = permission, pose: Pose = Pose(), put: @escaping @MainActor (AskCard) -> Void = { _ in }) -> Specimen {
            ask(label, facts, look: look, mono: mono, pose: pose, put: put)
        }
        return [
            card("open, a permission"),
            card("hover") { $0.buttons.first.map { Hover.put(over: $0, true) } },
            card("pressed") {
                guard let button = $0.buttons.first else { return }
                Hover.put(over: button, true)
                button.highlight(true)
            },
            card("focus") { $0.buttons.first?.holdsKeys = true },
            card("sending, the others disabled") { $0.show(.sending(.allow)) },
            card("open, a plan", plan),
            card("one choice, none chosen: Answer off", asking([region])),
            card("one choice, chosen", asking([region])) { $0.choices[0].onChoose() },
            card("one choice, hover", asking([region])) { Hover.put(over: $0.choices[1], true) },
            card("several choices, two chosen", asking([checks])) {
                $0.choices[0].onChoose()
                $0.choices[2].onChoose()
            },
            card("Other, in the person's own words", asking([region])) { $0.choices[3].onWords("eu-north-1, Stockholm") },
            card("own words alone, empty", asking([own])),
            card("own words alone, written", asking([own])) { $0.choices[0].onWords("staging-assets-eu") },
            card("two questions", asking([region, checks])) { $0.choices[1].onChoose() },
            card("a question sending", asking([region])) {
                $0.choices[0].onChoose()
                $0.show(.sending(.answer))
            },
            card("a question answered", asking([region])) { $0.show(.answered("Ada answered: eu-west-1.")) },
            card("answered", put: { $0.show(.answered("Ada allowed it.")) }),
            card("refused, open to answer again", put: { $0.show(.open, refused: "Sam answered this already.") }),
            card("withdrawn", put: { $0.show(.withdrawn("Claude stopped before it was answered.")) }),
            card("narrow", pose: Pose(width: 260)),
            card("narrow, a question", asking([checks]), pose: Pose(width: 260)) { $0.choices[1].onChoose() },
            card("overflow", long),
            card("right to left", pose: Pose(rightToLeft: true)),
            card("right to left, a question", asking([region]), pose: Pose(rightToLeft: true)) { $0.choices[0].onChoose() },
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
