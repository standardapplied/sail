import Foundation
import SailAPI
@testable import SailTerminal
import Testing

/// Who holds the keyboard, from what the host says.
@Suite struct ReattachWordsTests {
    /// The keyboard is here exactly when the host says it is this client's, whoever it names: a
    /// change naming this person on another of their clients takes it away, and one naming someone
    /// else in answer to Take Keyboard is never read as the grant. Closing while it is elsewhere
    /// says where the session goes on.
    @Test func theKeyboardIsHereOnlyWhenTheHostSaysItIsThisClients() {
        var keyboard = Keyboard(on: .mac)
        keyboard.writerChanged(to: "ana", yours: true, me: "ana")
        #expect(keyboard.elsewhere == nil && keyboard.said == nil && keyboard.stillRunning("harbor · dock") == nil)
        keyboard.writerChanged(to: "ana", yours: false, me: "ana")
        #expect(keyboard.said == "Typing here is paused: you took the keyboard in another window or on another Mac.")
        #expect(keyboard.stillRunning("harbor · dock 2") == "harbor · dock 2 is still running: the keyboard is with your other window or Mac.")
        for device in [Device.iPhone(.faceID), .iPad(.touchID)] {
            var onIOS = Keyboard(on: device)
            onIOS.writerChanged(to: "ana", yours: false, me: "ana")
            #expect(onIOS.said == "Typing here is paused: you took the keyboard on another device.")
            #expect(onIOS.stillRunning("dock") == "dock is still running: the keyboard is with your other device.")
        }
        keyboard.writerChanged(to: "uday", yours: false, me: "ana")
        #expect(keyboard.elsewhere == "uday", "someone else taking it as Take Keyboard is pressed is not the grant")
        #expect(keyboard.said == "Typing here is paused: the keyboard is with uday now.", "someone else is named")
        #expect(keyboard.stillRunning("harbor · dock") == "harbor · dock is still running: the keyboard is with uday.")
        keyboard.writerChanged(to: "ana", yours: true, me: "ana")
        #expect(keyboard.elsewhere == nil)
        keyboard.writerChanged(to: "ana", yours: false, me: "ana")
        keyboard.writerChanged(to: "", yours: false, me: "ana")
        #expect(keyboard.elsewhere == nil && keyboard.said == nil, "the holder left: no one holds it, and nothing is paused")
        #expect(keyboard.stillRunning("harbor · dock") == nil, "closing then ends by the close rule")

        var first = Keyboard(on: .mac), second = Keyboard(on: .mac)
        first.writerChanged(to: "ana", yours: false, me: "ana")
        second.writerChanged(to: "ana", yours: true, me: "ana")
        #expect(first.said != nil && second.said == nil, "of two of one person's clients pressing at once, the one that holds it never says paused")
    }

    /// A person asking to type on their phone takes the keyboard from their own other client by the
    /// asking; from someone else, from no one, and while it is here, the asking takes nothing.
    @Test func askingToTypeTakesTheKeyboardOnlyFromThePersonsOwnOtherClient() {
        var keyboard = Keyboard(on: .iPhone(.faceID))
        #expect(!keyboard.takenByAsking)
        keyboard.writerChanged(to: "ana", yours: false, me: "ana")
        #expect(keyboard.takenByAsking)
        keyboard.writerChanged(to: "uday", yours: false, me: "ana")
        #expect(!keyboard.takenByAsking)
        keyboard.writerChanged(to: "", yours: false, me: "ana")
        #expect(!keyboard.takenByAsking)
        keyboard.writerChanged(to: "ana", yours: true, me: "ana")
        #expect(!keyboard.takenByAsking)
        #expect(Keyboard.take == "Take keyboard" && Keyboard.notConnected.hasPrefix("This terminal is not connected"))
    }

    /// A keyboard no one holds is said only to someone other than the session's opener (an admin
    /// watching), with Take Keyboard; the opener is told nothing, since typing takes it. Until the
    /// opener is known, nothing is said and it is asked for.
    @Test func aFreeKeyboardIsSaidOnlyToSomeoneOtherThanItsOpener() {
        var admin = Keyboard(on: .mac)
        admin.writerChanged(to: "uday", yours: false, me: "ana")
        admin.writerChanged(to: "", yours: false, me: "ana")
        #expect(admin.said == nil && admin.needsOpener, "the opener is not known yet")
        admin.opener = "uday"
        #expect(admin.said == "No one holds the keyboard." && !admin.needsOpener)
        #expect(admin.stillRunning("harbor · dock") == nil)
        admin.writerChanged(to: "ana", yours: true, me: "ana")
        #expect(admin.said == nil, "taken")

        var unknown = Keyboard(on: .mac)
        unknown.writerChanged(to: "", yours: false, me: "uday")
        unknown.openerNotLearned()
        #expect(unknown.said == "No one holds the keyboard." && !unknown.needsOpener, "an opener that cannot be learned is never silence")
        unknown.writerChanged(to: "uday", yours: true, me: "uday")
        #expect(unknown.said == nil, "the opener's first key took it")

        var opener = Keyboard(on: .mac)
        opener.opener = "uday"
        opener.writerChanged(to: "", yours: false, me: "uday")
        #expect(opener.said == nil && !opener.needsOpener, "the opener's typing takes it")
    }
}
