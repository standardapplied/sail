import SailAPI
import SailChat
import SailDesign
import Testing

/// The buttons a card offers for each kind of request, an ask's and an inbox item's, in sentence case, the lead the ink primary:
/// a thread holds many cards, and a pane one flare fill.
@Suite struct CardButtonTests {
    @Test func eachRequestOffersItsDecisions() {
        let allow = CardButton(title: "Allow", kind: .inkPrimary, decision: .allow, trailing: false)
        let always = CardButton(title: "Always allow", kind: .secondary, decision: .allowAlways, trailing: false)
        let deny = CardButton(title: "Don’t allow", kind: .quiet, decision: .deny, trailing: true)
        #expect(CardButton.offered(.permission, always: true) == [allow, always, deny])
        #expect(CardButton.offered(.permission, always: false) == [allow, deny])
        #expect(CardButton.offered(.question, always: true) == [CardButton(title: "Answer", kind: .inkPrimary, decision: .answer, trailing: true)])
        #expect(CardButton.offered(.plan, always: true) == [
            CardButton(title: "Approve", kind: .inkPrimary, decision: .allow, trailing: false), CardButton(title: "Keep planning", kind: .quiet, decision: .deny, trailing: true),
        ])
    }
}
