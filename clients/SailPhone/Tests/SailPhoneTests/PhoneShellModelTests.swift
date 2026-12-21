import SailAPI
@testable import SailPhoneShell
import Testing

@MainActor
struct PhoneShellModelTests {
    private let me = FakeShell.me
    private var sail: String { me.channels[0].id }

    @Test func startsSignedOutAtTheInboxWithTheDrawerShut() {
        let model = PhoneShellModel()
        #expect(model.me == nil)
        #expect(model.selection == .inbox)
        #expect(!model.isDrawerOpen)
    }

    @Test func choosingAPlaceGoesThereAndPutsTheDrawerAway() {
        let model = PhoneShellModel(phase: .signedIn(me))
        model.openDrawer()
        model.select(.terminals)
        #expect(model.selection == .terminals)
        #expect(!model.isDrawerOpen)
        model.openDrawer()
        model.select(.channel(sail))
        #expect(model.selection == .channel(sail))
        #expect(model.channel?.name == "sail")
        #expect(model.title == "# sail")
        #expect(!model.isDrawerOpen)
    }

    @Test func aChannelThePersonIsNotInIsNotChosen() {
        let model = PhoneShellModel(phase: .signedIn(me))
        model.select(.terminals)
        model.openDrawer()
        model.select(.channel("nowhere"))
        #expect(model.selection == .terminals)
        #expect(model.isDrawerOpen, "a refused choice leaves the drawer as it was")
    }

    @Test func nothingIsChosenOrOpenedWhileSignedOut() {
        let model = PhoneShellModel()
        model.select(.terminals)
        model.openDrawer()
        #expect(model.selection == .inbox)
        #expect(!model.isDrawerOpen)
    }

    @Test func aChannelLeftGivesWayToTheInbox() {
        let model = PhoneShellModel(phase: .signedIn(me))
        model.select(.channel(sail))
        model.signedIn(Me(person: me.person, server: me.server, channels: [], inboxOpen: 0))
        #expect(model.selection == .inbox)
    }

    @Test func aFresherMeKeepsThePlace() {
        let model = PhoneShellModel(phase: .signedIn(me))
        model.select(.channel(sail))
        model.signedIn(Me(person: me.person, server: me.server, channels: me.channels, inboxOpen: 1))
        #expect(model.selection == .channel(sail))
    }

    @Test func signingOutResetsThePlaceAndShutsTheDrawer() {
        let model = PhoneShellModel(phase: .signedIn(me))
        model.select(.account)
        model.openDrawer()
        model.signOut()
        #expect(model.me == nil)
        #expect(model.selection == .inbox)
        #expect(!model.isDrawerOpen)
    }

    @Test func theDrawerOpensAndShuts() {
        let model = PhoneShellModel(phase: .signedIn(me))
        model.setDrawer(open: true)
        #expect(model.isDrawerOpen)
        model.setDrawer(open: false)
        #expect(!model.isDrawerOpen)
    }

    @Test func titlesNameThePlace() {
        let model = PhoneShellModel(phase: .signedIn(me))
        #expect(model.title == "Inbox")
        model.select(.terminals)
        #expect(model.title == "Terminals")
        model.select(.account)
        #expect(model.title == "Account")
    }
}
