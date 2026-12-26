import Foundation
import SailAPI
import SailDesign
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSession
@testable import SailSession
@testable import SailPhoneSessionDemo

/// New channel over Home: the name mended as it is typed, the wire's rule said only for what typing cannot mend; Create
/// channel busy while the create is on its way, the name off; a refusal said in the server's words with the name kept and Create on
/// again; and the channel the server made named, to open.
@MainActor
struct NewChannelTests {
    private func session(_ scripts: [any DemoScript] = []) async -> PhoneSession {
        let (session, _) = await Support.session(flaky: Flaky(DemoServer(goldens: Support.goldens, scripts: scripts)))
        return session
    }

    @Test func anEmptyNameSaysNothingAndCreatesNothing() async {
        let session = await session()
        let model = NewChannelModel(store: session.store)
        #expect(model.facts == NewChannelFacts(name: ""))
        #expect(!model.facts.creates && model.facts.error == nil)
        model.create()
        #expect(model.sent == nil)
        session.stop()
    }

    /// Capitals and spaces are mended as they are typed, so the rule is never said for them; what typing cannot mend is said, alone.
    @Test func aNameIsMendedAsItIsTypedAndOnlyWhatCannotBeMendedIsSaid() async {
        let session = await session()
        let model = NewChannelModel(store: session.store)
        model.type("Launch Plans")
        #expect(model.name == "launch-plans" && model.facts.error == nil && model.facts.creates)
        model.type("launch-plans!")
        #expect(model.name == "launch-plans!" && model.facts.error == "Lowercase letters, digits and dashes only." && !model.facts.creates)
        model.type("-ops")
        #expect(model.facts.error == "Start with a letter or a digit.")
        model.type(String(repeating: "a", count: ChannelName.most + 1))
        #expect(model.facts.error == "At most 64 characters.")
        #expect(NewChannelModel(store: session.store, name: "Q1 Plans").name == "q1-plans", "a launch's words were not mended")
        session.stop()
    }

    @Test func aCreateOnItsWayIsBusyAndHoldsTheName() async {
        let session = await session([NewChannelScript(.hangs)])
        let model = NewChannelModel(store: session.store, name: "launch")
        model.create()
        #expect(model.facts.stage == .creating && !model.facts.editable && !model.facts.creates && model.made == nil)
        model.end()
        session.stop()
    }

    @Test func aRefusalIsSaidInTheServersWordsAndCreateAsksAgainUnderTheSameName() async throws {
        let session = await session([NewChannelScript(.refuses)])
        let model = NewChannelModel(store: session.store, name: "app")
        model.create()
        #expect(await Support.eventually { model.facts.stage != .creating })
        #expect(model.facts.stage == .refused("Channel name 'app' is already taken.") && model.facts.error == "Channel name 'app' is already taken.")
        #expect(model.name == "app" && model.made == nil, "a taken name is kept and the sheet stays")
        #expect(model.facts.editable && model.facts.creates && model.made == nil)
        let first = try #require(model.sent)
        model.create()
        #expect(model.sent == first && model.facts.stage == .creating, "the same name was not asked again under its client id")
        #expect(await Support.eventually { model.facts.stage != .creating })
        model.type("app-2")
        #expect(model.facts.stage == .typing && model.facts.error == nil, "the refusal stood under another name")
        session.stop()
    }

    /// A name the server's rule refuses (WIRE.md 4zt Y5, `refusal-channel-create-invalid`) is said in its words under the field, Create
    /// leaving busy and on again, the name kept.
    @Test func aNameTheServersRuleRefusesIsSaidInItsWordsAndKept() async {
        let session = await session([NewChannelScript(.invalid)])
        let model = NewChannelModel(store: session.store, name: "launch")
        model.create()
        #expect(model.facts.stage == .creating)
        #expect(await Support.eventually { model.facts.stage != .creating })
        let words = "Channel name must be 1 to 64 lowercase letters, digits or hyphens starting with a letter or digit."
        #expect(model.facts.stage == .refused(words) && model.facts.error == words)
        #expect(model.name == "launch" && model.facts.editable && model.facts.creates && model.made == nil)
        session.stop()
    }

    @Test func theChannelTheServerMadeIsNamedToOpenAndLetGoOnceTheSheetGoes() async throws {
        let session = await session()
        let model = NewChannelModel(store: session.store, name: "app")
        model.create()
        #expect(await Support.eventually { model.made != nil })
        #expect(model.made == Support.app && session.store.me?.channels.contains { $0.id == Support.app } == true)
        let sent = try #require(model.sent)
        model.end()
        #expect(session.store.outcome(of: sent.clientID) == nil && model.sent == nil)
        session.stop()
    }

    @Test func nothingIsCreatedWhileTheServerCannotBeAsked() async {
        let session = await session()
        session.stop()
        let model = NewChannelModel(store: session.store, name: "launch")
        #expect(model.facts.help != nil && !model.facts.creates)
        model.create()
        #expect(model.sent == nil)
    }
}
