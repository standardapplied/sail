#if HAS_SQLITE
import Foundation
import SailAPI

/// What an agent has said, by its thread and `turn_id`: only the words, with no say in whether a turn is open (the copy says that, and
/// ``SailSync/spoken(in:)`` shows the words of exactly the turn it says). It holds words only for a thread the copy holds with that
/// turn open, and is pruned from the copy at the end of each ``SailSync/watchingWords(also:_:)`` body, which the writes of the stream and
/// of the reads of a thread, its list and its messages run in (what is shown is gated by the copy's turn at each ask, whatever the last
/// prune was). Never stored: a turn's `text` message finishes it. Frames
/// come by `index`; a frame that is not the next one waits, and the words are hidden until a read of the thread (the only answer
/// that carries `words` and `next_index`) says where they stand and the waiting frames join it.
struct WordsLane {
    struct Key: Hashable {
        let thread: String
        let turn: String
    }

    private struct Said {
        var agent: String
        var text = ""
        var next = 0
        var started = false
        var later: [Int: String] = [:]

        /// Whether the words are known from their start to their end.
        var known: Bool { started && later.isEmpty }

        mutating func absorbLater() {
            while let more = later.removeValue(forKey: next) {
                text += more
                next += 1
            }
        }
    }

    private var said: [Key: Said] = [:]
    private var finished: Set<Key> = []

    /// Takes a frame, and says whether the thread must be read to know the turn's words: frame 0 starts a turn; with words held, one
    /// below the next index is already in them, the next in order joins them, and one past it waits (the app was sent fewer); with
    /// nothing held, a frame past 0 waits too. A turn whose text message came is finished, and takes nothing more.
    mutating func take(_ words: Words) -> Bool {
        let key = Key(thread: words.threadID, turn: words.turnID)
        guard !finished.contains(key) else { return false }
        var held = said[key] ?? Said(agent: words.agent)
        if !held.started, words.index == 0 {
            held.started = true
            held.text = words.text
            held.next = 1
            held.absorbLater()
        } else if held.started, words.index == held.next {
            held.text += words.text
            held.next += 1
            held.absorbLater()
        } else if !held.started || words.index > held.next {
            held.later[words.index] = words.text
        }
        said[key] = held
        return !held.known
    }

    /// What the answer to a read of the thread says of its open turn: everything said so far, and the index of the next frame; the
    /// frames that waited for it join it. Words held that are already as far as the answer, or further, stay: the answer was true
    /// before frames the app has heard since. Without `words` the server no longer holds the turn's.
    mutating func seed(_ turn: ChannelThread.Turn, in thread: String) {
        let key = Key(thread: thread, turn: turn.turnID)
        guard !finished.contains(key) else { return }
        guard let words = turn.words, let next = turn.nextIndex else {
            said.removeValue(forKey: key)
            return
        }
        if let held = said[key], held.started, held.next >= next { return }
        var held = Said(agent: turn.agent, text: words, next: next, started: true, later: said[key]?.later ?? [:])
        held.later = held.later.filter { $0.key >= next }
        held.absorbLater()
        said[key] = held
    }

    /// The turn's `text` message came: it replaces the words, and no frame of the turn is taken after it.
    mutating func finish(thread: String, turn: String) {
        let key = Key(thread: thread, turn: turn)
        said.removeValue(forKey: key)
        finished.insert(key)
    }

    /// The threads anything is held of.
    func threads() -> [String] {
        Set(said.keys.map(\.thread)).union(finished.map(\.thread)).sorted()
    }

    /// The copy says the thread has this turn open, or none: what is held of any other turn of it is forgotten.
    mutating func keepOnly(turn: String?, in thread: String) {
        said = said.filter { $0.key.thread != thread || $0.key.turn == turn }
        finished = finished.filter { $0.thread != thread || $0.turn == turn }
    }

    /// Whether anything is held of the turn, shown or waiting for the thread to be read.
    func knows(turn: String, in thread: String) -> Bool {
        said[Key(thread: thread, turn: turn)] != nil
    }

    mutating func drop(thread: String) {
        said = said.filter { $0.key.thread != thread }
        finished = finished.filter { $0.thread != thread }
    }

    /// Whether words are held of the turn that leave a hole: frames that came past what the words reach.
    func hasHole(turn: String, in thread: String) -> Bool {
        guard let held = said[Key(thread: thread, turn: turn)] else { return false }
        return !held.known
    }

    /// What is held of the turn, when it is known from its first word and not empty.
    func words(of turn: String, in thread: String) -> Spoken? {
        guard let held = said[Key(thread: thread, turn: turn)], held.known, !held.text.isEmpty else { return nil }
        return Spoken(turnID: turn, agent: held.agent, text: held.text)
    }
}

/// An agent's words so far in a turn.
public struct Spoken: Equatable, Sendable {
    public let turnID: String
    public let agent: String
    public let text: String
}
#endif
