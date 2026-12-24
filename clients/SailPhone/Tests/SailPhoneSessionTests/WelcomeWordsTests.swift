import SailAPI
import Testing
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

/// The welcome's words on the iPhone: a short title, at most one short sentence, a primary of a few words and one quiet line, each
/// state said once (owner, 24 Dec).
@MainActor
struct WelcomeWordsTests {
    private let phone = Device.iPhone(.faceID)

    private func state(_ name: String) throws -> Welcome {
        try #require(DemoWelcome.state(name, on: phone))
    }

    @Test func eachScreenSaysOneShortSentenceOrNone() {
        #expect(WelcomeWords.lede(.address) == "Start with your team's server.")
        #expect(WelcomeWords.lede(.ticket) == "Paste your enrollment ticket.")
        #expect(WelcomeWords.lede(.back) == nil)
        for screen in [Welcome.Screen.address, .ticket] {
            #expect((WelcomeWords.lede(screen)?.split(separator: " ").count ?? 0) < 8)
        }
    }

    @Test func welcomeBackNamesTheServerOnceAndNeverItsScheme() throws {
        let back = try state("back")
        #expect(back.host == DemoServer.host)
        #expect(!back.host.contains("://"))
        #expect(WelcomeWords.lede(back.screen) == nil)
    }

    @Test func thePrimaryIsAFewWordsAndTheQuietLineLeadsToTheOtherScreen() {
        #expect(WelcomeWords.primary(.address) == "Continue")
        #expect(WelcomeWords.primary(.ticket) == "Create passkey")
        #expect(WelcomeWords.primary(.back) == "Sign in")
        #expect(WelcomeWords.other(.address, on: phone) == nil)
        #expect(WelcomeWords.other(.ticket, on: phone)?.before == "Already enrolled?" && WelcomeWords.other(.ticket, on: phone)?.link == "Sign in")
        #expect(WelcomeWords.other(.back, on: phone)?.before == "New on this iPhone?" && WelcomeWords.other(.back, on: phone)?.link == "Enroll")
        #expect(WelcomeWords.placeholder(.ticket) == "Ticket")
    }

    @Test func aStepUnderWaySaysWhatIsHappeningShort() throws {
        #expect(try state("connecting").busyWord == "Connecting")
        let creating = try state("enroll-creating")
        #expect(creating.busyWord == "Creating passkey")
        #expect(WelcomeWords.note(creating.stage, on: phone) == "Confirm with Face ID.")
        let confirming = try state("enroll-confirming")
        #expect(confirming.busyWord == "Signing in")
        #expect(WelcomeWords.note(confirming.stage, on: phone) == "Passkey created. Confirm once more.")
        let signing = try state("back-signing")
        #expect(WelcomeWords.note(signing.stage, on: phone) == "Confirm with Face ID.")
        #expect(WelcomeWords.note(nil, on: phone) == nil)
    }

    @Test func aCancelledSheetOnEnrollSaysNothingChangedShort() throws {
        #expect(try WelcomeWords.cancelled(state("enroll-cancelled")) == "Nothing changed. Paste the ticket again.")
        let created = try state("back-created")
        #expect(created.screen == .back)
        #expect(WelcomeWords.cancelled(created) == created.cancelled)
        #expect(try WelcomeWords.cancelled(state("back")) == nil)
    }

    @Test func aRefusalStandsInTheServersWords() throws {
        #expect(try state("enroll-refused").said.first == "This ticket is used, expired or not from harbor.sail.example.")
        #expect(try state("back-refused").said.first == "https://harbor.sail.example did not accept that passkey.")
    }

    @Test func everyFrameStateIsTheScreenItNames() throws {
        let screens: [String: Welcome.Screen] = [
            "back": .back, "back-signing": .back, "back-refused": .back, "back-cancelled": .back, "back-ended": .back, "back-created": .back,
            "enroll": .ticket, "enroll-creating": .ticket, "enroll-confirming": .ticket, "enroll-refused": .ticket, "enroll-cancelled": .ticket, "enroll-already-held": .ticket,
            "change": .address, "connecting": .address,
        ]
        for (name, screen) in screens {
            #expect(try state(name).screen == screen, "\(name)")
        }
        #expect(try state("back-ended").banner != nil)
        #expect(DemoWelcome.state("no-such-state", on: phone) == nil)
    }
}
