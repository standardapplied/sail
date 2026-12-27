import Foundation
import SailAPI
import SailDesign
import Testing

/// What a person may do with a thread's task and which of its fields they may change, as WIRE.md section 4g takes them from them:
/// the one source the Mac's menus and the phone's task sheet both offer from.
@Suite struct TaskOfferTests {
    static let me = "fde_me", grace = "fde_grace", carol = "fde_carol"

    enum Role: String, CaseIterable, Sendable {
        case other, accountable, claimant, both
    }

    static func task(_ stage: TaskStage, _ role: Role, needs: String = ChannelThread.BoardTask.nobody) -> ChannelThread.BoardTask {
        let accountable = [.accountable, .both].contains(role) ? me : grace
        let claimant = stage == .inProgress ? ([.claimant, .both].contains(role) ? me : carol) : nil
        return ChannelThread.BoardTask(
            stage: .known(stage), stageAt: Date(timeIntervalSince1970: 0), needs: needs, accountable: accountable, claimant: claimant,
            claimedAt: claimant.map { _ in Date(timeIntervalSince1970: 0) }
        )
    }

    nonisolated static let table: [(TaskStage, Role, blocked: Bool, waitedOn: Bool, [TaskOffer])] = [
        (.ready, .other, false, false, [.claim]),
        (.ready, .other, true, false, []),
        (.ready, .accountable, false, false, [.claim, .moveToDone, .drop, .takeOff]),
        (.ready, .accountable, true, false, [.moveToDone, .drop, .takeOff]),
        (.ready, .accountable, false, true, [.claim, .moveToDone]),
        (.inProgress, .claimant, false, false, [.moveToReview, .moveToDone, .release]),
        (.inProgress, .accountable, false, false, [.moveToReview, .moveToDone, .takeOver, .sendBack, .drop, .takeOff]),
        (.inProgress, .accountable, false, true, [.moveToReview, .moveToDone, .takeOver, .sendBack]),
        (.inProgress, .both, false, false, [.moveToReview, .moveToDone, .release, .drop, .takeOff]),
        (.inProgress, .other, false, false, []),
        (.inReview, .accountable, false, false, [.moveToDone, .sendBack, .drop, .takeOff]),
        (.inReview, .other, false, false, []),
        (.done, .accountable, false, false, [.reopen, .drop, .takeOff]),
        (.done, .other, false, false, []),
        (.dropped, .accountable, false, false, [.reopen, .takeOff]),
        (.dropped, .other, false, false, []),
    ]

    @Test(arguments: 0 ..< table.count)
    func eachPersonIsOfferedWhatTheServerTakesFromThem(_ row: Int) {
        let (stage, role, blocked, waitedOn, wanted) = Self.table[row]
        let offered = TaskOffer.offered(Self.task(stage, role), me: Self.me, blocked: blocked, waitedOn: waitedOn)
        #expect(offered == wanted, "\(stage) \(role.rawValue)\(blocked ? ", blocked" : "")\(waitedOn ? ", waited on" : ""): \(offered)")
    }

    /// The moves the server refuses everyone are offered to no one, whatever the person is to the task and whatever it waits for.
    @Test func whatNoOneMayDoIsNeverOffered() {
        for stage in TaskStage.allCases {
            for role in Role.allCases {
                for blocked in [false, true] {
                    for waitedOn in [false, true] {
                        let offered = TaskOffer.offered(Self.task(stage, role), me: Self.me, blocked: blocked, waitedOn: waitedOn)
                        #expect(!offered.contains(.addToBoard))
                        if stage == .ready { #expect(!offered.contains(.moveToReview) && !offered.contains(.release) && !offered.contains(.takeOver)) }
                        if stage == .dropped { #expect(!offered.contains(.moveToReview) && !offered.contains(.moveToDone) && !offered.contains(.drop)) }
                        if stage != .ready { #expect(!offered.contains(.claim)) }
                        if blocked { #expect(!offered.contains(.claim)) }
                        if waitedOn { #expect(!offered.contains(.drop) && !offered.contains(.takeOff)) }
                        if role == .other { #expect(offered == (stage == .ready && !blocked ? [.claim] : []), "\(stage): \(offered)") }
                    }
                }
            }
        }
    }

    @Test func aThreadOffTheBoardOffersOnlyAddingItAndAStageNotKnownOffersNothing() {
        #expect(TaskOffer.offered(nil, me: Self.me, blocked: false, waitedOn: false) == [.addToBoard])
        let unknown = ChannelThread.BoardTask(stage: .unknown("paused"), stageAt: Date(timeIntervalSince1970: 0), accountable: Self.me)
        #expect(TaskOffer.offered(unknown, me: Self.me, blocked: false, waitedOn: false).isEmpty)
        #expect(TaskEdit.allowed(unknown, me: Self.me).isEmpty)
    }

    /// Each move a change says asks its stage; a claim, a take-over, a release and taking it off are writes of their own.
    @Test func eachMoveAsksItsStage() {
        let stages: [TaskStage?] = TaskOffer.allCases.map { (offer: TaskOffer) -> TaskStage? in offer.change?.stage }
        let changes: [Bool] = TaskOffer.allCases.map { (offer: TaskOffer) -> Bool in offer.change != nil }
        #expect(stages == [nil, nil, .inReview, .done, nil, nil, .ready, .ready, .dropped, nil])
        #expect(changes == [true, false, true, true, false, false, true, true, true, false])
        #expect(TaskOffer.allCases.filter(\.takesAway) == [.drop, .takeOff])
        #expect(TaskOffer.allCases.map(\.busy) == ["Adding", "Claiming", "Moving", "Moving", "Releasing", "Taking over", "Moving", "Moving", "Dropping", "Taking off"])
    }

    /// Who is accountable is the accountable person's to change; whom it waits on the claimant's or theirs while it is not done or
    /// dropped; what it waits for theirs alone. Anyone else changes nothing.
    @Test func eachFieldIsChangedOnlyByWhomTheServerLets() {
        #expect(TaskEdit.allowed(Self.task(.ready, .accountable), me: Self.me) == [.accountable, .needs, .waitsFor])
        #expect(TaskEdit.allowed(Self.task(.inProgress, .claimant), me: Self.me) == [.needs])
        #expect(TaskEdit.allowed(Self.task(.inProgress, .both), me: Self.me) == [.accountable, .needs, .waitsFor])
        #expect(TaskEdit.allowed(Self.task(.done, .accountable), me: Self.me) == [.accountable, .waitsFor])
        #expect(TaskEdit.allowed(Self.task(.dropped, .accountable), me: Self.me) == [.accountable, .waitsFor])
        for stage in TaskStage.allCases {
            #expect(TaskEdit.allowed(Self.task(stage, .other), me: Self.me).isEmpty, "\(stage)")
        }
    }

    /// A restricted thread's task waits for nothing (WIRE.md 4g): what it waits for is no one's to change there.
    @Test func aRestrictedThreadsTaskWaitsForNothing() {
        #expect(TaskEdit.allowed(Self.task(.ready, .accountable), me: Self.me, restricted: true) == [.accountable, .needs])
        #expect(TaskEdit.allowed(Self.task(.inProgress, .claimant), me: Self.me, restricted: true) == [.needs])
    }
}
