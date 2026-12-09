import AppKit
import SailControls
import SailLook

/// The board card in each state.
@MainActor
extension GalleryEntry {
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
}
