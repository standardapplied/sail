import SailAPI
import SailDesign
import SailSession
import Foundation
import Synchronization
import SwiftUI

/// What a test counts: how many times a line's body was evaluated, and a conversation's, so that "the agent's words redraw one row
/// and nothing over it" is a number. Nothing in a release build.
public enum ChatCounters {
    private static let lines = Atomic<Int>(0)

    /// How many line bodies have been evaluated since launch (always 0 in a release build).
    public static var lineBodies: Int {
        lines.load(ordering: .relaxed)
    }

    static func line() {
        #if DEBUG
        lines.add(1, ordering: .relaxed)
        #endif
    }

    private static let conversations = Atomic<Int>(0)

    /// How many times a conversation's content has been built since launch (always 0 in a release build).
    public static var conversationBodies: Int {
        conversations.load(ordering: .relaxed)
    }

    static func conversation() {
        #if DEBUG
        conversations.add(1, ordering: .relaxed)
        #endif
    }
}

/// One line of the conversation by what it is of: a message, a routine's wake as a quiet divider (joined with the day's name where
/// it opens a day, under the quiet checks folded before it), an ask's card, or the sub-threads an agent started. Equatable on the line alone (the actions are the same every
/// draw), so a line is drawn again only when its facts change.
public struct ThreadLineView: View, Equatable {
    private let line: ThreadLine
    private let actions: ChatActions

    public init(_ line: ThreadLine, actions: ChatActions = ChatActions()) {
        self.line = line
        self.actions = actions
    }

    nonisolated public static func == (first: Self, second: Self) -> Bool {
        first.line == second.line
    }

    public var body: some View {
        let _ = ChatCounters.line()
        switch line.facts {
        case .message where line.divider != nil:
            if let divider = line.divider {
                VStack(spacing: Look.Space.l) {
                    if let quiet = divider.quiet { QuietChecksLine(quiet) }
                    DateSeparator(Self.words(of: divider, day: line.day))
                }
            }
        case let .message(facts) where line.signIn != nil:
            if let harness = line.signIn {
                VStack(alignment: .leading, spacing: Look.Space.xs) {
                    MessageRowView(facts, comment: line.comment, names: line.names)
                    SignInNoteAction(harness: harness, thread: actions.thread, still: actions.shown)
                }
            }
        case let .message(facts) where !line.refs.isEmpty:
            VStack(alignment: .leading, spacing: 0) {
                MessageRowView(facts, comment: line.comment, names: line.names, tryAgain: { actions.tryAgain(line.key) }, toggleSteps: { actions.toggleSteps(line.key) })
                RefsBlock(refs: line.refs, open: actions.openRef)
            }
        case let .message(facts):
            MessageRowView(facts, comment: line.comment, names: line.names, tryAgain: { actions.tryAgain(line.key) }, toggleSteps: { actions.toggleSteps(line.key) })
        case let .ask(facts):
            AskCardView(facts, answer: { actions.answer(line.key, $0) }, editFirst: { actions.editFirst(EditFirst(key: line.key, question: $0, draft: $1)) })
        case let .spawned(facts):
            SpawnBlockView(facts, inspect: actions.inspect, takeOver: actions.takeOver)
        }
    }

    /// How far this line stands under the one before it: an agent's folded work stands right under the words it did, its line's own
    /// height giving it room.
    public var above: Double {
        switch line.facts {
        case .message(.steps) where line.divider == nil: 0
        case let .message(facts) where line.divider == nil: MessageRowMeasure.above(facts)
        default: ConversationMeasure.gap
        }
    }

    /// Whether this line says its own day's name: a divider that opens its day says it in its own words, not over them.
    public var saysDay: Bool {
        line.divider != nil
    }

    /// A divider's words: its own, or after the name of the day it opens.
    static func words(of divider: WakeDivider, day: Date?, now: Date = .now, calendar: Calendar = .current) -> String {
        day.map { divider.after(day: ThreadWords.day($0, now: now, calendar: calendar)) } ?? divider.words
    }
}

/// Sign in, under the note that the person's sign-in of a harness ended in a thread of theirs: the note's words stay the server's, why it
/// did not open (or that it is open) and the button under them, at the note's leading edge, the button's own touch room above it
/// the gap. Its own view, so where the sign-in stands redraws it alone.
private struct SignInNoteAction: View {
    let harness: String
    let thread: String?
    let still: StillShown
    @Environment(\.agentSignIns) private var signIns

    var body: some View {
        if signIns != nil {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                SignInLine(harness: harness, thread: thread)
                SignInButton(harness: harness, named: EnvironmentWords.agent(harness), thread: thread, still: still)
            }
        }
    }
}

