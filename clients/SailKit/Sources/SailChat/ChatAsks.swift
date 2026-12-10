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
    public static let alwaysKeeps = "What Always Allow keeps"
    /// Said on a question's card whose questions an answer cannot tell apart (``QuestionDraft/repeats(_:)``).
    public static let repeatedQuestions = "Sail can’t send an answer to this: two of its questions are worded the same."
    public static let modeWaits = "Change it once this turn ends"

    /// A request this app cannot read, said as a card's eyebrow says it needs the person.
    public static let unreadableAsking = "\(needsYou) · \(unreadable)"

    /// A card's eyebrow: that it needs the person, and what the agent asks.
    public static func asking(_ asked: ChatModel.Request.Asked, harness: String) -> String {
        let what = switch asked {
        case let .permission(permission): wants(.permission, kind: permission.kind)
        case .question: wants(.question, kind: nil)
        default: wants(.plan, kind: nil)
        }
        return "\(needsYou) · \(harness) \(what)"
    }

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

    /// What a call acts on, a line each: the command, each file changed with its lines changed,
    /// the path, the search, the address, a tool's input.
    public static func detail(_ detail: ChatDetail) -> [String] {
        let lines: [String?] = switch detail {
        case let .command(command): [command.line]
        case let .edit(changes): changes.map(change)
        case let .read(read): [read.path]
        case .search: [target(detail)]
        case let .fetch(fetch): [fetch.address]
        case let .other(other): [other.input]
        case .unknown: []
        }
        return lines.compactMap(\.self).filter { !$0.isEmpty }
    }

    private static func change(_ change: ChatDetail.Change) -> String? {
        guard let path = change.path else { return nil }
        func count(_ text: String?) -> Int {
            text.map { $0.isEmpty ? 0 : $0.split(separator: "\n", omittingEmptySubsequences: false).count } ?? 0
        }
        let moved = change.from.map { "\($0) → " } ?? ""
        return "\(moved)\(path)  +\(count(change.after)) −\(count(change.before))"
    }

    /// Every sentence Always Allow keeps, whole; nil where it is not offered.
    public static func always(_ permission: ChatItem.Permission) -> String? {
        let sentences = permission.always.flatMap(\.words)
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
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

    /// A request closed, folded into one row: what it asked in its own words, and how it closed.
    public struct Folded: Equatable, Sendable {
        public let asked: String
        public let outcome: String

        public var line: String {
            [asked, outcome].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    /// A request closed, folded into one row in the person's words: what it asked (a question's
    /// answers by their headers; a plan as the plan), then how it was answered and, when not by this
    /// person on this `device`, by whom; withdrawn; or not answered.
    public static func folded(_ request: ChatModel.Request, harness: String, person: String?, on device: Device) -> Folded {
        let asked = title(request.asked)
        switch request.closed {
        case let .answered(answered)?:
            let who = answered.by != person ? answered.by : request.elsewhere ? "\(answered.by) on \(device.another)" : nil
            if case let .question(question) = request.asked, answered.decision == .known(.answer) {
                return Folded(asked: given(answered.answers ?? [], to: question), outcome: who ?? "")
            }
            let outcome = ([outcome(answered, plan: request.isPlan)] + [who].compactMap(\.self)).joined(separator: " · ")
            return Folded(asked: request.isPlan ? "" : asked, outcome: outcome)
        case .withdrawn?: return Folded(asked: asked, outcome: "\(harness) no longer waits for this")
        case .ended?, .refused?, nil: return Folded(asked: asked, outcome: "Not answered")
        }
    }

    private static func title(_ asked: ChatModel.Request.Asked) -> String {
        switch asked {
        case let .permission(permission): permission.words ?? ""
        case let .question(question): question.questions.first.map { $0.header ?? QuestionDraft.key($0) } ?? ""
        case .plan: "Plan"
        case .unreadable: unreadable
        }
    }

    /// Each answer after its question's header, or its text where it has none.
    private static func given(_ answers: [ChatItem.Answer], to question: ChatItem.Question) -> String {
        answers.map { answer in
            let header = question.questions.first { QuestionDraft.key($0) == answer.question }?.header ?? answer.question
            return "\(header): " + (answer.chosen + [answer.own].compactMap(\.self)).joined(separator: ", ")
        }.joined(separator: " · ")
    }

    private static func outcome(_ answered: ChatItem.Answered, plan: Bool) -> String {
        let said = answered.message.map { ": \($0)" } ?? ""
        switch answered.decision {
        case .known(.allow): return plan ? "Plan approved" : "Allowed"
        case .known(.allowAlways): return "Always allowed"
        case .known(.deny): return (plan ? "Kept planning" : "Not allowed") + said
        default: return "Answered"
        }
    }

    /// The composer's placeholder: what its words do now.
    public static func placeholder(_ redirect: ChatConversation.Redirect?, harness: String, project: String) -> String {
        switch redirect {
        case .deny?: "Or tell \(harness) what to do instead"
        case .own?: "Or answer in your own words"
        case nil: "Ask \(harness) to change, explain or build something in \(project)"
        }
    }

    /// What came of the login a turn failed for, under the failure's words.
    public static func login(_ outcome: ChatLoginOutcome?) -> String? {
        switch outcome {
        case .refused?: "The login was refused."
        case let .limited(resets)?: resets.map { "The login is out of quota until \($0)." } ?? "The login is out of quota."
        case .undelivered?: "Sail could not hand over the login."
        case .unknown?, nil: nil
        }
    }

    /// The words after "/" while the draft is "/" and a name being typed; nil otherwise.
    public static func slash(_ draft: String) -> String? {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return nil }
        return String(draft.dropFirst())
    }
}

extension ChatModel.Request {
    /// Whether it is drawn as a card: open, or closed by the server refusing this Mac's answer,
    /// which its card says until the log closes it; one this app cannot read is a line.
    public var asksOnACard: Bool {
        asked != .unreadable && (closed == nil || closed == .refused)
    }

    /// A question whose questions an answer cannot tell apart (``QuestionDraft/repeats(_:)``).
    public var repeats: Bool {
        if case let .question(question) = asked { QuestionDraft.repeats(question.questions) } else { false }
    }

    var isPlan: Bool {
        if case .plan = asked { return true }
        return false
    }
}
