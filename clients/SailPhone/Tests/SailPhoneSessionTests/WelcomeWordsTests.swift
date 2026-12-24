import SailAPI
import Testing
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

/// The welcome's words on the iPhone, the kit's that the Mac says too but where the iPhone's must differ: a short title, at most one
/// short sentence, a primary of a few words and one quiet line, each state said once (owner, 24 Dec).
@MainActor
struct WelcomeWordsTests {
    private let phone = Device.iPhone(.faceID)

    private func state(_ name: String) throws -> Welcome {
        try #require(DemoWelcome.state(name, on: phone))
    }

    @Test func eachScreenSaysOneShortSentenceOrNone() throws {
        #expect(try state("change").lede == "Start with your team's server.")
        #expect(try state("enroll").lede == "Paste your enrollment ticket.")
        #expect(try state("back").lede == nil)
        for name in ["change", "enroll"] {
            #expect(try (state(name).lede?.split(separator: " ").count ?? 0) < 8, "\(name)")
        }
    }

    @Test func welcomeBackNamesTheServerOnceAndNeverItsScheme() throws {
        let back = try state("back")
        #expect(back.host == DemoServer.host)
        #expect(!back.host.contains("://"))
        #expect(back.lede == nil)
    }

    @Test func thePrimaryIsAFewWordsAndTheQuietLineLeadsToTheOtherScreen() throws {
        #expect(Welcome.primary(.address) == "Continue")
        #expect(Welcome.primary(.ticket) == "Create passkey")
        #expect(Welcome.primary(.back) == "Sign in")
        #expect(Welcome.other(.address, on: phone) == nil)
        let enroll = try state("enroll"), back = try state("back")
        #expect(enroll.other?.before == "Already enrolled?" && enroll.other?.link == "Sign in" && enroll.other?.after == nil)
        #expect(back.other?.before == "New on this iPhone?" && back.other?.link == "Enroll" && back.other?.after == nil)
        #expect(Welcome.ticketField.placeholder == "Ticket" && Welcome.ticketField.help == nil && Welcome.addressField.help == nil)
    }

    @Test func enrollThatFindsThePasskeyHeldSaysItOnceUnderItsOwnTitle() throws {
        let held = try state("enroll-already-held")
        #expect(WelcomeWords.title(held, holdsPasskey: true) == "Already enrolled")
        #expect(held.refusal?.sentence(on: phone) == "This iPhone already has your passkey.")
        #expect(WelcomeWords.title(held, holdsPasskey: false) == "Enroll this iPhone")
        #expect(try WelcomeWords.title(state("back"), holdsPasskey: false) == "Welcome back, Uday")
    }

    @Test func aStepUnderWaySaysWhatIsHappeningShort() throws {
        #expect(try state("connecting").busyWord == "Connecting")
        let creating = try state("enroll-creating")
        #expect(creating.busyWord == "Creating passkey")
        #expect(creating.note?.words == "Confirm with Face ID.")
        let confirming = try state("enroll-confirming")
        #expect(confirming.busyWord == "Signing in")
        #expect(confirming.note?.words == "Passkey created. Confirm once more.")
        #expect(try state("back-signing").note?.words == "Confirm with Face ID.")
        #expect(try state("back").note == nil)
    }

    @Test func aCancelledSheetIsOneQuietLineNeverAnError() throws {
        let enroll = try state("enroll-cancelled")
        #expect(enroll.cancelled == "Nothing changed. Paste the ticket again." && enroll.said.isEmpty)
        let created = try state("back-created")
        #expect(created.screen == .back && created.cancelled == "Passkey created. Sign in with it." && created.said.isEmpty)
        let back = try state("back-cancelled")
        #expect(back.cancelled == "Cancelled." && back.said.isEmpty && back.refusal == nil)
        #expect(try state("back").cancelled == nil)
    }

    @Test func aRefusalStandsInTheServersWordsNamingTheServerWithoutItsScheme() throws {
        #expect(try state("enroll-refused").said.first == "This ticket is used, expired or not from harbor.sail.example.")
        #expect(try state("back-refused").said.first == "harbor.sail.example did not accept that passkey.")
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
