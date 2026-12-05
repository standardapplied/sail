import Foundation
import SailAPI
import SailChat
import Testing

/// On the main actor, as the app keeps its defaults: on Linux, Foundation's `UserDefaults` finds a
/// suite by the user name `getpwuid` gives, which another thread's lookup can overwrite, and a
/// write made then lands where no read looks.
@MainActor @Suite struct ChatDraftsTests {
    static func person(_ handle: String) -> WorkspacesModel.Person {
        WorkspacesModel.Person(handle: handle, admin: false, confirmed: true, controlPlane: "https://sail.harbor.dev")
    }

    /// What was typed in a chat is there at the next launch, each chat its own; emptied, or the
    /// chat ended, nothing of it stays.
    @Test func aDraftIsKeptByChatAcrossALaunch() throws {
        let name = "sail-drafts-\(UUID().uuidString)", uday = Self.person("uday")
        let drafts = ChatDrafts(try #require(UserDefaults(suiteName: name)))
        #expect(drafts.draft(of: "chat-1", for: uday) == nil)
        drafts.keep("half a thought", of: "chat-1", for: uday)
        drafts.keep("another", of: "chat-2", for: uday)
        let relaunched = ChatDrafts(try #require(UserDefaults(suiteName: name)))
        #expect(relaunched.draft(of: "chat-1", for: uday)?.words == "half a thought" && relaunched.draft(of: "chat-2", for: uday)?.words == "another")
        relaunched.keep("", of: "chat-1", for: uday)
        #expect(drafts.draft(of: "chat-1", for: uday) == nil && drafts.draft(of: "chat-2", for: uday) != nil)
    }

    /// Words given back while the chat was away stand before what was typed, with why; given
    /// back again they are not there twice; once the person has them in the box and types, they
    /// are words typed like any other.
    @Test func wordsNotSentStandBeforeWhatWasTyped() throws {
        let drafts = ChatDrafts(try #require(UserDefaults(suiteName: "sail-drafts-\(UUID().uuidString)"))), uday = Self.person("uday")
        drafts.keep("typed since", of: "chat-1", for: uday)
        drafts.giveBack("Fix the berths", because: "The chat ended.", to: "chat-1", for: uday)
        drafts.giveBack("Fix the berths\nAnd the piers", because: "The chat ended.", to: "chat-1", for: uday)
        let draft = try #require(drafts.draft(of: "chat-1", for: uday))
        #expect(draft.words == "Fix the berths\nAnd the piers\ntyped since" && draft.reason == "The chat ended." && !draft.notSent.isEmpty)
        drafts.keep(draft.words + "!", of: "chat-1", for: uday)
        #expect(drafts.draft(of: "chat-1", for: uday) == ChatDrafts.Draft(typed: "Fix the berths\nAnd the piers\ntyped since!"))
    }

    /// Signing out removes every draft; so does anyone else signing in on the device.
    @Test func signingOutOrAnotherPersonRemovesThem() throws {
        let drafts = ChatDrafts(try #require(UserDefaults(suiteName: "sail-drafts-\(UUID().uuidString)"))), uday = Self.person("uday")
        drafts.keep("mine", of: "chat-1", for: uday)
        #expect(drafts.draft(of: "chat-1", for: Self.person("mira")) == nil)
        drafts.forget()
        #expect(drafts.draft(of: "chat-1", for: uday) == nil)
        drafts.keep("mine", of: "chat-1", for: uday)
        drafts.keep("hers", of: "chat-9", for: Self.person("mira"))
        #expect(drafts.draft(of: "chat-1", for: uday) == nil)
    }
}
