import Foundation

/// What a person answers a request of their agent with: allow it, allow it with the words it would post edited first, allow it
/// always, deny it with their words or none, or answer a question, each of its questions by its text.
public enum ChatAnswer: Encodable, Equatable, Sendable {
    case allow
    /// Allows a company agent's post with the person's words in place of its draft (`edited_text`, WIRE.md 4v, K3c): sent only for a
    /// `post_message` approval, whose draft the server replaces with these words before it posts.
    case allowEdited(String)
    case allowAlways
    case deny(String?)
    case answer([String: Given])

    /// One question's answer: labels of its own choices, or the person's own words; sent as WIRE.md
    /// 4c says, `{ chosen: [label] }` or `{ own: text }`, never both.
    public enum Given: Encodable, Equatable, Sendable {
        case chosen([String])
        case own(String)

        private enum CodingKeys: String, CodingKey {
            case chosen, own
        }

        public func encode(to encoder: any Encoder) throws {
            var given = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case let .chosen(labels): try given.encode(labels, forKey: .chosen)
            case let .own(words): try given.encode(words, forKey: .own)
            }
        }
    }

    public var decision: ChatDecision {
        switch self {
        case .allow, .allowEdited: .allow
        case .allowAlways: .allowAlways
        case .deny: .deny
        case .answer: .answer
        }
    }

    private enum CodingKeys: String, CodingKey {
        case decision, message, answers
        case editedText = "edited_text"
    }

    public func encode(to encoder: any Encoder) throws {
        var answer = encoder.container(keyedBy: CodingKeys.self)
        try answer.encode(decision, forKey: .decision)
        switch self {
        case let .deny(words): try answer.encodeIfPresent(words, forKey: .message)
        case let .answer(answers): try answer.encode(answers, forKey: .answers)
        case let .allowEdited(words): try answer.encode(words, forKey: .editedText)
        case .allow, .allowAlways: break
        }
    }
}

