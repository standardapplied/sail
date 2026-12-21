import SailDesign
import SailSession
import Foundation
import Synchronization
import SwiftUI

/// What a test counts: how many times a line's body was evaluated, so that "the agent's words redraw one row" is a number. Nothing in a
/// release build.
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
}

/// One line of the conversation by what it is of: a message, an ask's card, or the sub-threads an agent started. Equatable on the
/// line alone (the actions are the same every draw), so a line is drawn again only when its facts change.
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
        case let .message(facts):
            MessageRowView(facts, comment: line.comment, names: line.names, tryAgain: { actions.tryAgain(line.key) }, toggleSteps: { actions.toggleSteps(line.key) })
        case let .ask(facts):
            AskCardView(facts) { actions.answer(line.key, $0) }
        case let .spawned(facts):
            SpawnBlockView(facts, inspect: actions.inspect, takeOver: actions.takeOver)
        }
    }

    /// How far this line stands under the one before it.
    public var above: Double {
        if case let .message(facts) = line.facts { MessageRowMeasure.above(facts) } else { ConversationMeasure.gap }
    }
}
