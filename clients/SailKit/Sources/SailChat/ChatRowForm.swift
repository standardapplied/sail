import SailAPI

extension ChatModel.Kind {
    /// The form a row is drawn in, on every device: a person's message, the agent's text, a tool
    /// call, a card that asks, the turn's failure, one quiet line, or the harness signed out.
    public enum Form: Equatable, Sendable {
        case said, text, tool, card, failed, line, signedOut
    }

    public var form: Form {
        switch self {
        case .said: .said
        case .text: .text
        case .tool: .tool
        case let .request(request): request.asksOnACard ? .card : .line
        case .failed: .failed
        case .note: .line
        case .signedOut: .signedOut
        }
    }

    /// Tool rows and folded requests one after another read as one list, at the tool rows' pitch.
    public var listed: Bool {
        switch self {
        case .tool: true
        case let .request(request): request.closed != nil && !request.asksOnACard
        default: false
        }
    }

    /// Whether it is a card still waiting for the person's answer.
    public var asks: Bool {
        if case let .request(request) = self { request.closed == nil && request.asksOnACard } else { false }
    }
}

/// One quiet line of the conversation: its words in `tone`, the first of them, `lead`, in a tone
/// of their own.
public struct ChatLine: Hashable, Sendable {
    public let words: String
    public let tone: ChatWords.Tone
    public let lead: String
    public let leadTone: ChatWords.Tone

    /// `words` in `tone`; given a `lead`, those first words in `leadTone`.
    public init(words: String, tone: ChatWords.Tone, lead: String = "", leadTone: ChatWords.Tone? = nil) {
        self.words = words
        self.tone = tone
        self.lead = lead
        self.leadTone = leadTone ?? tone
    }
}

extension ChatWords {
    /// The quiet line a row of the `line` form says, nil for any other row: a note in its own
    /// words; a request this app cannot read, said as a card says it needs the person while it is
    /// open; a request closed, folded into what it asked and then how it closed.
    public static func line(_ kind: ChatModel.Kind, harness: String, person: String?, on device: Device) -> ChatLine? {
        switch kind {
        case let .note(note):
            return ChatLine(words: ChatWords.note(note), tone: .tertiary)
        case let .request(request) where request.closed == nil && !request.asksOnACard:
            return ChatLine(words: unreadableAsking, tone: .secondary, lead: needsYou, leadTone: .needsYou)
        case let .request(request) where !request.asksOnACard:
            return foldedLine(request, harness: harness, person: person, on: device)
        default:
            return nil
        }
    }

    /// A card's request on one line, where a device draws no card for it yet: while it waits, that
    /// it needs the person and what the agent asks, each said once; closed, folded as any request.
    public static func cardLine(_ request: ChatModel.Request, harness: String, person: String?, on device: Device) -> ChatLine {
        guard request.closed == nil else { return foldedLine(request, harness: harness, person: person, on: device) }
        return ChatLine(words: asking(request.asked, harness: harness), tone: .secondary, lead: needsYou, leadTone: .needsYou)
    }

    private static func foldedLine(_ request: ChatModel.Request, harness: String, person: String?, on device: Device) -> ChatLine {
        let folded = folded(request, harness: harness, person: person, on: device)
        return ChatLine(words: folded.line, tone: .tertiary, lead: folded.asked, leadTone: .secondary)
    }
}
