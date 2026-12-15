import Foundation
import SailAPI

/// What a person chose on a question card so far: per question, the labels chosen and their own
/// words under Other. Kept by the conversation, so a card made again shows what was chosen.
public struct QuestionDraft: Equatable, Sendable {
    private var chosen: [Int: Set<String>] = [:]
    private var others: Set<Int> = []
    private var own: [Int: String] = [:]

    public init() {}

    public func chose(_ label: String?, in index: Int) -> Bool {
        label.map { chosen[index, default: []].contains($0) } ?? others.contains(index)
    }

    public func words(in index: Int) -> String {
        own[index] ?? ""
    }

    /// Chooses `label` on question `index`, Other where nil: the one choice of a single choice, one
    /// more or one less of several.
    public mutating func choose(_ label: String?, in index: Int, multiple: Bool) {
        guard multiple else {
            chosen[index] = label.map { [$0] } ?? []
            if label == nil { others.insert(index) } else { others.remove(index) }
            return
        }
        guard let label else { return others.formSymmetricDifference([index]) }
        chosen[index, default: []].formSymmetricDifference([label])
    }

    /// Other's words on question `index`, which choose Other as they are typed; erased, they choose
    /// nothing: on a multiple choice Other is chosen no more, so Answer is not off for want of words,
    /// and a single choice keeps its one choice, Other's or the label chosen since.
    public mutating func write(_ words: String, in index: Int, multiple: Bool) {
        own[index] = words
        let wanted = !words.isEmpty
        if others.contains(index) != wanted { choose(nil, in: index, multiple: multiple) }
    }

    /// The answer to `questions`, one per question named by its text: the labels chosen in the
    /// question's order; with Other, its words as typed after them, as own words, since the server
    /// takes labels or own words, never both; nil while one has neither, and for questions worded
    /// the same (``repeats(_:)``).
    public func answer(_ questions: [ChatItem.Asked]) -> ChatAnswer? {
        guard !Self.repeats(questions) else { return nil }
        var answers: [String: ChatAnswer.Given] = [:]
        for (index, asked) in questions.enumerated() {
            let labels = asked.choices.compactMap(\.label).filter { chosen[index, default: []].contains($0) }
            let words = others.contains(index) ? own[index] ?? "" : nil
            guard words.map({ !$0.allSatisfy(\.isWhitespace) }) ?? !labels.isEmpty else { return nil }
            answers[Self.key(asked)] = words.map { ChatAnswer.Given.own((labels + [$0]).joined(separator: ", ")) } ?? ChatAnswer.Given.chosen(labels)
        }
        return .answer(answers)
    }

    /// Whether two of `questions` go by the same name: an answer (WIRE.md 4c) names each question
    /// by its text, so it cannot answer both.
    public static func repeats(_ questions: [ChatItem.Asked]) -> Bool {
        Set(questions.map(key)).count < questions.count
    }

    /// The name a question's answer goes by: its text.
    public static func key(_ asked: ChatItem.Asked) -> String {
        asked.question ?? asked.header ?? ""
    }
}

extension ChatWords {
    /// Said on a question's card whose questions an answer cannot tell apart (``QuestionDraft/repeats(_:)``).
    public static let repeatedQuestions = "Sail can’t send an answer to this: two of its questions are worded the same."

    /// What an agent asks for, after its name: a permission's call by its `kind`, a question, a plan.
    public static func wants(_ type: AskRequestType, kind: Open<ChatToolKind>?) -> String {
        switch type {
        case .permission: "wants to \(verb(kind ?? .unknown("")))"
        case .question: "has a question"
        case .plan: "has a plan"
        }
    }

    /// What a call of `kind` does, after "wants to".
    static func verb(_ kind: Open<ChatToolKind>) -> String {
        switch kind {
        case .known(.command): "run a command"
        case .known(.edit): "edit a file"
        case .known(.read): "read a file"
        case .known(.search): "search"
        case .known(.web): "fetch a page"
        default: "use a tool"
        }
    }

    /// Why an answer was not taken, said on its card: the server's words and what to do; nothing
    /// for an ended sign-in, which the welcome says.
    public static func refusal(_ error: SailError) -> String? {
        switch error {
        case .signIn: nil
        case let .refused(refusal): ([refusal.message] + [refusal.action].compactMap(\.self)).joined(separator: " ")
        default: error.description
        }
    }
}
