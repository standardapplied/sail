import Foundation
import SailAPI

/// The words a thread's screens say, each once.
public enum ThreadWords {
    /// A restricted thread's lock, on hover.
    public static let restricted = "Only its participants can read this thread"
    /// Where the person's unread messages begin.
    public static let new = "New"

    /// An agent's folded work (`message.steps`): how long it worked, in the units an age is said in
    /// (``Ago/span(_:)``), and how many steps it took, "Worked for 6 min, 14 steps".
    public static func worked(steps: Int, seconds: Double) -> String {
        "Worked for \(Ago.span(seconds)), \(steps) \(steps == 1 ? "step" : "steps")"
    }

    /// What a thread's composer says before the person writes.
    public static let reply = "Reply", firstMessage = "Write the first message"
    /// Over the composer of a thread whose agent the person may not direct: why it offers no Queue and no Stop, and that the
    /// server hands the agent nothing they write.
    public static let commentsOnly = "Only this thread’s owner directs its agent. Your reply is a comment, and the agent does not see it."

    /// A new thread's title field, which it may go without.
    public static let title = "Title (optional)"
    /// The thread pane when its thread is gone: removed, or no longer the person's to read.
    public static let gone = "This thread is gone"
    /// The thread pane when its read failed.
    public static let unread = "Sail can’t read this thread"
    /// A thread's Terminal and Files before it has a computer.
    public static let noComputer = "No computer yet", noComputerBody = "Terminal and Files come with the thread’s computer."
    /// What its owner's Terminal and Files offer before it has one, and after it failed.
    public static let startComputer = "Start Computer", tryAgain = "Try Again"
    /// Its owner's Start Computer while the start is on its way.
    public static let startingWord = "Starting"
    /// A thread's Terminal and Files while its computer is being made or started.
    public static let startingComputer = "Starting this thread’s computer", startingComputerBody = "Terminal and Files open once it runs."
    /// A thread's Files while its computer is stopped, and its Terminal made before it stopped: a Terminal a person opens starts it.
    public static let computerStopped = "This thread’s computer is stopped", computerStoppedBody = "Start it to open its Files."
    public static let computerStoppedTerminalBody = "Start it to reconnect its Terminal."
    /// A thread's Terminal and Files when its computer's last make or start failed, said over why, to its owner.
    public static let couldNotStart = "Couldn’t start"
    /// A start of a thread's computer whose answer never came: the server may have begun it.
    public static let notKnownStartedComputer = "Not known whether it started. Start Computer asks again."
    /// Why the header's button for `part` does nothing while Sail no longer asks the server, on hover: the connection's word where
    /// it has one ("Terminal: signed out", "Terminal: update Sail"), else that Sail is not connected.
    public static func notConnected(_ part: ThreadPart, _ word: String?) -> String {
        "\(part.said): " + (word.map { $0.prefix(1).lowercased() + $0.dropFirst() } ?? "not connected")
    }

    /// What the header's glyph is to VoiceOver; its state's word is its value.
    public static let status = "Status"
    /// The pane beside the conversation: its close, and its way back where it took the conversation's place.
    public static let close = "Close", backToConversation = "Back to the conversation"
    /// A thread's Files whose first ticket was refused or could not be asked, over why.
    public static let filesRefused = "Sail can’t open this thread’s files"
    /// Why a thread's file with unsaved text cannot be saved now, while it is kept past its thread, in its line.
    public static let keptSignedOut = "Signed out. Your changes are kept here until you sign in again."
    public static let keptNotConnected = "Not connected to this thread’s computer. Your changes are kept here."
    public static let keptGone = "This thread or its computer is gone. Your changes are kept here: copy them before you close the file."
    public static let keptChanged = "This thread’s computer changed while you were away. Your changes are kept here: copy them before you close the file."
    /// What a file over a thread's tree offers, putting it behind the tree with its text kept.
    public static let showFiles = "Show Files"
    /// A new thread's row in its channel's list while the server has not answered, or did not take it.
    public static let starting = "Starting", notStarted = "Not started"
    /// What such a row offers: to ask again for one that may be started, to let go of one that was not.
    public static let askAgain = "Ask Again", discard = "Discard"
    /// A post, under its card, and a new thread, over its composer, whose outcome is not known: the server may have it.
    public static let notKnownSent = "Not known whether it was sent.", notKnownStarted = "Not known whether it was started. Send asks again; Sail keeps asking if you leave."

    /// How an agent's ask was answered, said on its card and as the answer's own line: who answered
    /// and what they decided, in the words the chat's card says it with ("Ada allowed it.", "Ada
    /// approved the plan.", "Ada answered: eu-west-1."), a denial's words after it.
    public static func answered(by name: String, _ decision: Open<ChatDecision>, plan: Bool, message: String? = nil, answers: JSONValue? = nil) -> String {
        let said = message.map { ": \($0)" } ?? ""
        switch decision {
        case .known(.allow): return plan ? "\(name) approved the plan." : "\(name) allowed it."
        case .known(.allowAlways): return "\(name) always allowed it."
        case .known(.deny): return (plan ? "\(name) kept it planning" : "\(name) did not allow it") + said + "."
        default:
            let given = Self.given(answers)
            return given.isEmpty ? "\(name) answered." : "\(name) answered: \(given)."
        }
    }

    /// A question's answers as the server keeps them (`{ question: { chosen: [label] } | { own } }`):
    /// each question's choices or own words, the questions in their order by name.
    private static func given(_ answers: JSONValue?) -> String {
        guard case let .object(questions)? = answers else { return "" }
        return questions.keys.sorted().compactMap { key -> String? in
            guard case let .object(answer)? = questions[key] else { return nil }
            if case let .string(own)? = answer["own"] { return own }
            guard case let .array(chosen)? = answer["chosen"] else { return nil }
            return chosen.compactMap { if case let .string(label) = $0 { label } else { nil } }.joined(separator: ", ")
        }.joined(separator: " · ")
    }
}

/// A part of a thread (MODEL, threads rule 5): its conversation, always shown, and its owner's Terminal and Files, which open in a
/// pane beside it.
public enum ThreadPart: CaseIterable, Equatable, Sendable {
    case conversation, terminal, files

    public var said: String {
        switch self {
        case .conversation: "Conversation"
        case .terminal: "Terminal"
        case .files: "Files"
        }
    }

    /// The parts a thread offers the person: its owner all three, everyone else its conversation.
    public static func offered(owner: Bool) -> [ThreadPart] {
        owner ? allCases : [.conversation]
    }
}

/// Why a thread's Terminal and Files cannot be opened: Sail no longer asks the server (signed out, an update needed, stopped),
/// with the connection's word where it has one. A thread with no computer yet, or one starting, stopped or failed, opens them:
/// its owner's pane says the computer's state and offers its start.
public enum ThreadPartsOff: Equatable, Sendable {
    case notConnected(String?)

    /// Why `part`'s button is off, on hover.
    public func said(_ part: ThreadPart) -> String {
        switch self {
        case let .notConnected(word): ThreadWords.notConnected(part, word)
        }
    }
}

/// What a thread's header says: its title, that only its participants read it, and the parts the
/// person is offered.
public struct ThreadHeaderFacts: Equatable, Sendable {
    public let title: String
    /// `thread.visibility` is `restricted`.
    public let restricted: Bool
    public let parts: [ThreadPart]

    public init(title: String, restricted: Bool = false, parts: [ThreadPart] = [.conversation]) {
        self.title = title
        self.restricted = restricted
        self.parts = parts
    }

    /// The parts it opens beside the conversation, its owner's Terminal and Files; none for anyone else.
    public var beside: [ThreadPart] {
        parts.filter { $0 != .conversation }
    }
}

/// A thread's header bar's measures: a channel's header's bar, edges and title; its state's glyph
/// leading, a group's gap before the title; the lock a mark before its label is, after the title;
/// the task's words in the label style, secondary, a group's gap after the title (or the lock);
/// its buttons small and square, a cluster's gap apart, a group's gap after the words; the title
/// never under the least a channel's name keeps. The pane beside the conversation has a bar of the
/// same height, its tabs and its close small controls a group's gap in from its edges.
public enum ThreadHeaderMeasure {
    public static let height = ChannelHeaderMeasure.height
    public static let leading = ChannelHeaderMeasure.leading, trailing = ChannelHeaderMeasure.trailing
    public static let title = ChannelHeaderMeasure.title, task = TextStyle<TextFace.Sans>.label
    public static let glyph = StatusGlyph.side, glyphGap = Look.Space.m
    public static let lock = ButtonSize.mark, lockGap = ButtonSize.markGap
    public static let control = ButtonSize.small, controlGap = Look.Space.xs, gap = Look.Space.m
    public static let titleLeast = ChannelHeaderMeasure.nameLeast
    public static let sideInset = Look.Space.m
}

/// One row of a thread's conversation as its row draws it.
public enum MessageFacts: Equatable, Sendable {
    /// Someone else's message, `at` the time it came: a person's words as typed, an agent's in
    /// Markdown; under its author's name unless it follows one of theirs (`grouped`).
    case said(by: Author, at: String, text: String, grouped: Bool)
    /// The person's own message, on the trailing side in its card, as its sending stands.
    case mine(text: String, sending: Sending)
    /// An agent's words as it says them, its working mark in the time's place.
    case speaking(by: String, text: String, grouped: Bool)
    /// An agent's folded work: one line, and its steps under it while it is open.
    case steps(Steps)
    /// A quiet line in words: a note of Sail's or the harness's, or an answer ("Ada allowed it").
    case line(String)
    /// Where the person's unread messages begin.
    case new

    /// Who wrote a message: a person, or an agent ("Claude, for Ada").
    public struct Author: Equatable, Sendable {
        public let name: String
        public let agent: Bool

        public init(_ name: String, agent: Bool = false) {
            self.name = name
            self.agent = agent
        }
    }

    /// Where the person's own message stands: on its way, the server's, not known to be either (the server may have it), or
    /// refused with its reason.
    public enum Sending: Equatable, Sendable {
        case pending, sent, unconfirmed
        case failed(String)

        /// What is said under it, with Try Again, while the server did not answer that it has it: that it is not known, or why
        /// it was refused.
        public var why: String? {
            switch self {
            case .pending, .sent: nil
            case .unconfirmed: ThreadWords.notKnownSent
            case let .failed(why): why
            }
        }

        /// Drawn in the pending strength: until the server has it.
        public var dimmed: Bool {
            self != .sent
        }
    }

    /// An agent's folded work (`message.steps`): how many steps, how long it worked in seconds,
    /// and, once read, its steps' lines.
    public struct Steps: Equatable, Sendable {
        public let count: Int
        public let worked: Double
        public let open: Bool
        public let lines: [Step]

        public init(count: Int, worked: Double, open: Bool = false, lines: [Step] = []) {
            self.count = count
            self.worked = worked
            self.open = open
            self.lines = lines
        }

        public var said: String {
            ThreadWords.worked(steps: count, seconds: worked)
        }
    }

    /// One step as its line says it: its words, what it acted on, and how it went.
    public struct Step: Equatable, Sendable {
        public let words: String
        public let target: String
        public let meta: String
        public let failed: Bool

        public init(_ words: String, target: String = "", meta: String = "", failed: Bool = false) {
            self.words = words
            self.target = target
            self.meta = meta
            self.failed = failed
        }
    }

    /// It follows a message of the same author's, and stands nearer it.
    public var grouped: Bool {
        switch self {
        case let .said(_, _, _, grouped), let .speaking(_, _, grouped): grouped
        case .mine, .steps, .line, .new: false
        }
    }
}

/// A conversation row's measures: its author's name strong, the time in the micro style a row's
/// gap after it; its words a cluster's gap under that line; a quiet line in the small style; under
/// the person's refused message, a cluster's gap down, its reason in the small style and Try Again
/// small, a group's gap apart; the unread boundary's word in the eyebrow style a group's gap after
/// its hairline.
public enum MessageRowMeasure {
    public static let author = TextStyle<TextFace.Sans>.labelStrong, time = TextStyle<TextFace.Sans>.micro, words = TextStyle<TextFace.Sans>.body
    public static let timeGap = RowStyle.gap, under = Look.Space.xs
    public static let line = TextStyle<TextFace.Sans>.small
    public static let failedGap = Look.Space.xs, againGap = Look.Space.s, again = ButtonSize.small
    public static let newGap = Look.Space.s

    /// How far a row stands under the one before it: a block's gap within one author's run, a
    /// row's gap otherwise.
    public static func above(_ facts: MessageFacts) -> Double {
        facts.grouped ? ConversationMeasure.blockGap : ConversationMeasure.gap
    }
}
