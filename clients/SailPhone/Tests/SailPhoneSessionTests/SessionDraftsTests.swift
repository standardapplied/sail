import Foundation
import SailAPI
import SailSession
import Testing
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

@MainActor
struct SessionDraftsTests {
    private func defaults() -> UserDefaults {
        let name = "SessionDraftsTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func drafts(_ defaults: UserDefaults?, scope: String? = "s.p") -> SessionDrafts {
        SessionDrafts(defaults: defaults, scope: { scope })
    }

    @Test func aDraftIsKeptUnderItsThreadAndLetGoOnceSent() {
        let drafts = drafts(nil)
        drafts.keep("half a thought", for: "t1")
        drafts.keep("another", for: "t2")
        #expect(drafts.draft(for: "t1") == "half a thought" && drafts.draft(for: "t2") == "another")
        drafts.drop("t1")
        #expect(drafts.draft(for: "t1") == nil && drafts.draft(for: "t2") == "another")
    }

    @Test func noWordsKeepsNothingAndClearsWhatWasKept() {
        let drafts = drafts(nil)
        drafts.keep("words", for: "t")
        drafts.keep("  \n ", for: "t")
        #expect(drafts.draft(for: "t") == nil && drafts.count == 0)
    }

    @Test func draftsSurviveTheAppAndTheOldestGoFirst() {
        let kept = defaults()
        let drafts = drafts(kept)
        for number in 0 ..< SessionDrafts.most + 5 { drafts.keep("draft \(number)", for: "t\(number)") }
        #expect(drafts.count == SessionDrafts.most)
        #expect(drafts.draft(for: "t0") == nil && drafts.draft(for: "t\(SessionDrafts.most + 4)") != nil)
        let later = self.drafts(kept)
        #expect(later.count == SessionDrafts.most && later.draft(for: "t10") == "draft 10" && later.draft(for: "t0") == nil)
    }

    @Test func aThreadAndASubThreadWritingTogetherDoNotOverwriteEachOther() {
        // One store for the session: the parent's draft and the sub-thread's, each written as typed, are both there after.
        let kept = defaults()
        let session = drafts(kept)
        session.keep("about the parent", for: "parent")
        session.keep("about the child", for: "child")
        session.keep("about the parent, more", for: "parent")
        let reread = drafts(kept)
        #expect(reread.draft(for: "parent") == "about the parent, more" && reread.draft(for: "child") == "about the child")
    }

    @Test func twoStoresOverTheSameDefaultsEachWriteOnlyTheirOwnEntry() {
        // What a draft written by one is not undone by another that never touched it.
        let kept = defaults()
        let one = drafts(kept), two = drafts(kept)
        one.keep("first", for: "a")
        two.keep("second", for: "b")
        one.keep("first, again", for: "a")
        #expect(drafts(kept).draft(for: "b") == "second" && drafts(kept).draft(for: "a") == "first, again")
    }

    @Test func draftsBelongToThePersonAtTheirServer() {
        let kept = defaults()
        drafts(kept, scope: "harbor.ada").keep("for Ada", for: "t")
        #expect(drafts(kept, scope: "harbor.bob").draft(for: "t") == nil)
        #expect(drafts(kept, scope: "other.ada").draft(for: "t") == nil)
        #expect(drafts(kept, scope: "harbor.ada").draft(for: "t") == "for Ada")
    }

    @Test func nothingIsKeptWhileNoOneIsKnown() {
        let kept = defaults()
        let unknown = drafts(kept, scope: nil)
        unknown.keep("held", for: "t")
        #expect(unknown.draft(for: "t") == "held")
        #expect(drafts(kept, scope: "s.p").draft(for: "t") == nil)
        #expect(kept.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("phone.draft") })
    }

    @Test func signingOutLetsEveryDraftGo() {
        let kept = defaults()
        let session = drafts(kept)
        session.keep("one", for: "a")
        session.keep("two", for: "b")
        session.removeAll()
        #expect(session.draft(for: "a") == nil && drafts(kept).draft(for: "b") == nil && drafts(kept).count == 0)
        #expect(kept.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("phone.draft") })
    }

    @Test func aScreenshotsDraftIsNeverWritten() {
        let kept = defaults()
        let session = drafts(kept)
        session.keep("for a picture", for: "t", persist: false)
        #expect(session.draft(for: "t") == "for a picture")
        #expect(drafts(kept).draft(for: "t") == nil)
        #expect(kept.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("phone.draft") })
    }

    @Test func aNewThreadsDraftIsKeptPerChannel() {
        #expect(SessionDrafts.newThread(in: "c1") != SessionDrafts.newThread(in: "c2"))
        #expect(SessionDrafts.newThread(in: nil) != SessionDrafts.newThread(in: "c1"))
    }

    @Test func signingOutOfTheAppLetsTheSessionsDraftsGo() async {
        let kept = defaults()
        let (environment, _) = PhoneEnvironment.demo(goldens: Support.goldens, reachWithin: .seconds(1), suite: "sh.standardapplied.sail.demo.test.\(UUID().uuidString)")
        let app = PhoneApp(environment: environment) { client in
            let store = SessionStore(client: client)
            return PhoneSession(store: store, drafts: SessionDrafts(defaults: kept) { store.me.map { $0.server.id + "." + $0.person.id } })
        }
        await app.launchApp()
        #expect(await Support.eventually { app.session?.store.me != nil })
        app.session?.drafts.keep("unsent", for: "t")
        #expect(kept.dictionaryRepresentation().keys.contains { $0.hasPrefix("phone.draft.") })
        _ = app.signOut()
        #expect(app.session == nil)
        #expect(kept.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("phone.draft") })
    }
}
