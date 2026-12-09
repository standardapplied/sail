#if HAS_SQLITE
import Foundation
import SailAPI
import SailLocalCopy

/// What interrupts the engine. Each ends what is in flight through ``SailSync/interrupt(_:)``, and what it owed is asked for again by
/// ``SailSync/resume(_:)``: no other place ends the engine's work or asks for it again.
enum Interruption: Equatable {
    /// ``SailSync/stop()``: the run of the loop ends with the work; asked again at the next ``SailSync/start()``.
    case stop
    /// A `hello`, `live` or `reset` this app cannot read: the copy is dropped whole and the connection starts again from nothing.
    case unreadable
    /// The server is another than the copy's (a `hello`, or the answer to a read of the person): the copy is dropped whole, and so is
    /// what the person typed for the other server.
    case anotherServer
    /// A reset of everything: the copy is dropped whole, and the connection goes on.
    case resetAll
    /// A reset of a scope: the connection goes on.
    case resetScope
    /// The copy's file was reopened: what was in flight is of the other file's time, and the connection starts again from the file.
    case reopened
    /// The copy holds no cursor, so the stream is asked after a fresh read of the person: what is in flight was asked before it and
    /// may be answered as of an older cursor, which no connection will tell what came after.
    case startedAfresh

    /// Whether the copy is dropped whole, so that nothing it held can be what a read is for.
    var wipes: Bool {
        switch self {
        case .unreadable, .anotherServer, .resetAll: true
        case .stop, .resetScope, .reopened, .startedAfresh: false
        }
    }
}

/// What the interruptions since the last time the engine asked again ended and still owe. What is owed to the server (a message not
/// sent, a read mark) lives in the copy and is asked from there, so only what the engine alone knows is kept here.
struct Interrupted {
    /// The reads that were in flight, and the changes told while a list was in flight that the older answer may lack.
    var reads: [Read] = []
    var remembered: [String: Set<String>] = [:]
    /// What the person typed was for another server: it is never sent to this one.
    var foreign = false
    /// What is owed to the server waits to be sent from the copy: so it is for a new engine, and after every interruption.
    var sends = true

    /// An interruption that drops the copy whole makes moot what was kept for what the copy held: the reads (the person and what a
    /// screen has open are asked of themselves after it, by the hello or the reset) and the changes remembered for lists.
    mutating func dropWhatTheWipeMadeMoot() {
        reads = []
        remembered = [:]
    }

    mutating func absorb(_ other: Interrupted) {
        reads = Array(Set(reads).union(other.reads)).sorted { "\($0)" < "\($1)" }
        remembered.merge(other.remembered) { $0.union($1) }
        foreign = foreign || other.foreign
        sends = sends || other.sends
    }
}

extension SailSync {
    /// What `resume(_:)` asks again.
    struct Parts: OptionSet {
        let rawValue: Int
        /// What is owed to the server: the messages not sent and the read marks owed, sent from the copy.
        static let sends = Parts(rawValue: 1)
        /// What was read: the person, what a screen has open, and the reads that were in flight.
        static let reads = Parts(rawValue: 2)
    }

    /// The one place the engine's work is ended: every read, send and owed read in flight, and the starts of threads; with a stop, the
    /// loop and the connection too. What it ended is kept, to be asked again by ``resume(_:)``, and answered.
    @discardableResult
    func interrupt(_ why: Interruption) -> Interrupted {
        let (keys, remembered) = reads.cancelAll()
        sends.cancelAll()
        owing.cancelAll()
        starts.cancelAll()
        if why == .stop {
            book.cancelAll()
            link.end()
        }
        var ended = Interrupted(reads: keys, remembered: remembered, foreign: why == .anotherServer)
        interrupted.absorb(ended)
        if why.wipes {
            interrupted.dropWhatTheWipeMadeMoot()
            ended.dropWhatTheWipeMadeMoot()
        }
        return ended
    }

    /// The one place what an interruption owed is asked for again, the part of it `parts` names, once.
    ///
    /// - `sends`: every message the copy holds not yet sent, thread by thread, and every read mark it owes; with the reads of the
    ///   threads that hold an unsent message, for the stream may have told of it while the copy was dropped. Moot when the interruption
    ///   was another server's: what was typed for one server is not for another, and the copy drops it when it holds the other's person.
    /// - `reads`: the person and what a screen has open, which the hello (or a reset) asks of itself; and each read that was in flight
    ///   and the interruption did not make moot, with the changes remembered for the lists among them. A screen that closed meanwhile
    ///   asks for nothing. After a wipe of the copy nothing else is asked: nothing it held is there for a read to be for. A thread
    ///   started by the person (`startThread`) is not asked again: its caller is told it ended.
    func resume(_ parts: Parts) {
        if parts.contains(.sends) { resumeSends() }
        if parts.contains(.reads) { resumeReads() }
    }

    /// The connection, or the request for one, ends and the stream is asked for again from what the copy holds, after `why` interrupted
    /// the engine's work. What was owed to the server is asked again at once; the reads, by the hello that comes.
    func restart(after why: Interruption) {
        interrupt(why)
        link.restart()
        resume(.sends)
    }

    private func resumeSends() {
        let foreign = interrupted.foreign
        interrupted.foreign = false
        interrupted.sends = false
        guard !foreign else { return }
        let threads = Set(copy.unsent().map(\.threadID)).sorted()
        threads.forEach { deliver(thread: $0) }
        copy.owed().forEach { deliver($0) }
        threads.forEach { read(.openingThread($0)) }
    }

    private func resumeReads() {
        let ended = interrupted
        interrupted.reads = []
        interrupted.remembered = [:]
        reads.remember(ended.remembered)
        read(.me)
        readOpen()
        for key in ended.reads where !key.isAskedOfOpen { read(key) }
    }
}
#endif
