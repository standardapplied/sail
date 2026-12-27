import SailSession
import Testing
@testable import SailPhoneChannels

/// A thread's toast says the person's own mark once the server took it as asked, and nothing else: not a mark the store did not send,
/// not one refused, not one answered the other way, not another device's; Undo says only that it failed, in the server's words.
struct DoneToastTests {
    @Test func aMarkTheServerTookAsAskedIsSaidOnce() {
        var toast = DoneToast()
        toast.marked(done: true, sent: true)
        #expect(toast.settle(done: true, outcome: .underWay) == nil, "nothing while it is on its way")
        #expect(toast.settle(done: true, outcome: nil) == .marked)
        #expect(toast.settle(done: true, outcome: nil) == nil, "said once")
        toast.marked(done: false, sent: true)
        #expect(toast.settle(done: false, outcome: nil) == .reopened)
    }

    @Test func aMarkTheStoreDidNotSendSaysNothing() {
        var toast = DoneToast()
        toast.marked(done: true, sent: false)
        #expect(toast.settle(done: true, outcome: nil) == nil)
    }

    @Test func aRefusedMarkIsNoToast() {
        var toast = DoneToast()
        toast.marked(done: true, sent: true)
        #expect(toast.settle(done: false, outcome: .refused("Not yours to mark.")) == nil)
        #expect(toast.settle(done: false, outcome: nil) == nil)
    }

    @Test func aMarkAnsweredTheOtherWaySaysNothing() {
        var toast = DoneToast()
        toast.marked(done: true, sent: true)
        #expect(toast.settle(done: false, outcome: nil) == nil, "another device reopened it meanwhile")
    }

    @Test func anotherDevicesMarkIsNeverSaid() {
        var toast = DoneToast()
        #expect(toast.settle(done: true, outcome: nil) == nil)
        #expect(toast.settle(done: false, outcome: nil) == nil)
    }

    @Test func undoSaysOnlyThatItFailedInTheServersWords() {
        var toast = DoneToast()
        toast.marked(done: true, sent: true)
        #expect(toast.settle(done: true, outcome: nil) == .marked)
        toast.undid(sent: true)
        #expect(toast.settle(done: false, outcome: nil) == nil, "it took: nothing more")
        toast.undid(sent: true)
        #expect(toast.settle(done: true, outcome: .refused("The thread is archived.")) == .undoFailed("The thread is archived."))
        toast.undid(sent: true)
        #expect(toast.settle(done: true, outcome: .unconfirmed("Sail lost the connection.")) == .undoFailed("Sail lost the connection."))
    }
}
