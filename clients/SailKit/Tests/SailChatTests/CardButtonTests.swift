import SailAPI
import SailChat
import SailDesign
import Testing

/// The buttons a card offers for each kind of request, one list for the chat's card and an ask's.
@Suite struct CardButtonTests {
    @Test func eachRequestOffersItsDecisions() {
        let allow = CardButton(title: "Allow", kind: .primary, decision: .allow, trailing: false)
        let always = CardButton(title: "Always Allow", kind: .secondary, decision: .allowAlways, trailing: false)
        let deny = CardButton(title: "Don’t Allow", kind: .quiet, decision: .deny, trailing: true)
        #expect(CardButton.offered(.permission, always: true) == [allow, always, deny])
        #expect(CardButton.offered(.permission, always: false) == [allow, deny])
        #expect(CardButton.offered(.question, always: true) == [CardButton(title: "Answer", kind: .primary, decision: .answer, trailing: true)])
        #expect(CardButton.offered(.plan, always: true) == [
            CardButton(title: "Approve", kind: .primary, decision: .allow, trailing: false), CardButton(title: "Keep Planning", kind: .quiet, decision: .deny, trailing: true),
        ])
    }
}
