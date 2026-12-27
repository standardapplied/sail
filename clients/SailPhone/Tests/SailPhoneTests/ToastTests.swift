import SailPhoneShell
@testable import SailTouchLook
import Testing

/// The toast's rules, apart from how it draws: one at a time, a new one in place of the one shown; it goes once its stay is over
/// unless VoiceOver's focus holds it; a stay of a toast replaced does not put away the one after it; its action is done once and
/// takes it away; and VoiceOver hears each as it comes. Its stay is waited on by the test's word, never the clock.
@MainActor
struct ToastTests {
    /// Stays that end only when the test says so, all at once.
    @MainActor
    private final class Stays {
        private var waiting: [CheckedContinuation<Void, Never>] = []

        var count: Int {
            waiting.count
        }

        func wait(_: Duration) async {
            await withCheckedContinuation { waiting.append($0) }
        }

        func end() {
            let ended = waiting
            waiting = []
            for stay in ended { stay.resume() }
        }
    }

    private static func settle() async {
        for _ in 0 ..< 20 { await Task.yield() }
    }

    @Test func aNewToastTakesThePlaceOfTheOneShownAndItsOldStayLeavesItBe() async {
        let stays = Stays()
        var heard: [String] = []
        let toasts = Toasts(wait: { await stays.wait($0) }, announce: { heard.append($0) })
        toasts.show("Restored")
        await Self.settle()
        toasts.show("Marked done", action: "Undo") {}
        #expect(toasts.shown?.words == "Marked done" && toasts.shown?.action == "Undo")
        #expect(heard == ["Restored", "Marked done, Undo"])
        await Self.settle()
        stays.end()
        await Self.settle()
        #expect(toasts.shown == nil, "the stay of the one shown ends it; the replaced one's stay was let go")
    }

    @Test func aToastStaysWhileVoiceOverHoldsItAndGoesAfter() async {
        let stays = Stays()
        let toasts = Toasts(wait: { await stays.wait($0) }, announce: { _ in })
        toasts.show("Row added")
        await Self.settle()
        toasts.hold(true)
        stays.end()
        await Self.settle()
        #expect(toasts.shown?.words == "Row added", "held by VoiceOver's focus, it stays")
        toasts.hold(false)
        await Self.settle()
        #expect(stays.count == 1, "let go, its stay starts again")
        stays.end()
        await Self.settle()
        #expect(toasts.shown == nil)
    }

    @Test func itsActionIsDoneOnceAndTakesItAway() async {
        let toasts = Toasts(wait: { _ in await Task.yield() }, announce: { _ in })
        var undone = 0
        toasts.show("Deleted plan.md", action: "Undo") { undone += 1 }
        let id = toasts.shown?.id ?? -1
        toasts.act(id)
        toasts.act(id)
        #expect(undone == 1 && toasts.shown == nil)
    }

    /// A tap on a toast that a new one has replaced (it is fading out) does nothing: never the replacement's action.
    @Test func aTapOnAReplacedToastDoesNotDoTheNewOnesAction() {
        let toasts = Toasts(wait: { _ in }, announce: { _ in })
        var done: [String] = []
        toasts.show("Marked done", action: "Undo") { done.append("reopen") }
        let fading = toasts.shown?.id ?? -1
        toasts.show("Deleted plan.md", action: "Undo") { done.append("restore") }
        toasts.act(fading)
        #expect(done.isEmpty && toasts.shown?.words == "Deleted plan.md")
    }

    /// Signing out, or another company's session, puts the toast away and lets go of VoiceOver's hold: no toast acts on a session
    /// that is gone.
    @Test func aSignOutOrACompanyChangePutsTheToastAway() {
        let shell = PhoneShellModel(phase: .signedOut)
        let toasts = shell.toasts
        toasts.show("Marked done", action: "Undo") {}
        toasts.hold(true)
        shell.signOut()
        #expect(toasts.shown == nil)
        shell.keep(scope: "a")
        toasts.show("Row added")
        shell.keep(scope: "b")
        #expect(toasts.shown == nil)
    }

    @Test func anActionWithNothingToDoIsNotDrawn() {
        let toasts = Toasts(wait: { _ in }, announce: { _ in })
        toasts.show("Copied", action: "Undo")
        #expect(toasts.shown?.action == nil)
    }

    @Test func itStandsAboveTheHighestFloorInSight() {
        let toasts = Toasts(wait: { _ in }, announce: { _ in })
        toasts.floor("tabs", at: 780)
        toasts.floor("composer", at: 700)
        #expect(toasts.floors.values.min() == 700)
        toasts.floor("composer", at: nil)
        #expect(toasts.floors.values.min() == 780)
    }
}
