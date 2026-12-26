import SailAPI
import SailChat
import SailDesign
import Testing

/// The buttons a card offers for each kind of request, an ask's and an inbox item's, in sentence case, the lead the primary, ink as
/// every primary is.
@Suite struct CardButtonTests {
    @Test func eachRequestOffersItsDecisions() {
        let allow = CardButton(title: "Allow", kind: .primary, decision: .allow, trailing: false)
        let always = CardButton(title: "Always allow", kind: .secondary, decision: .allowAlways, trailing: false)
        let deny = CardButton(title: "Don’t allow", kind: .quiet, decision: .deny, trailing: true)
        #expect(CardButton.offered(.permission, always: true) == [allow, always, deny])
        #expect(CardButton.offered(.permission, always: false) == [allow, deny])
        #expect(CardButton.offered(.question, always: true) == [CardButton(title: "Answer", kind: .primary, decision: .answer, trailing: true)])
        #expect(CardButton.offered(.plan, always: true) == [
            CardButton(title: "Approve", kind: .primary, decision: .allow, trailing: false, busy: "Approving"),
            CardButton(title: "Keep planning", kind: .quiet, decision: .deny, trailing: true, busy: "Sending"),
        ])
        #expect(CardButton.offered(.permission, always: true).map(\.busy) == ["Allowing", "Allowing", "Denying"])
        #expect(CardButton.offered(.question, always: false).map(\.busy) == ["Sending"])
    }
}
