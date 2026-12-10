import Foundation

/// The types of item a chat's log holds, in the server's order: what Sail itself logs, then what
/// the harness said.
public enum ChatItemType: String, CaseIterable, Sendable {
    case message, delivered, told, answered
    case modeSet = "mode_set"
    case modelSet = "model_set"
    case session
    case modeChanged = "mode_changed"
    case models
    case modelChanged = "model_changed"
    case text, tool
    case toolDone = "tool_done"
    case permission, question, plan, withdrawn, retrying, compacted, interrupted, refused, unreadable
    case signedOut = "signed_out"
    case selfStarted = "self_started"
    case failed
    case turnEnded = "turn_ended"
}

/// What a tool call works on, by the `type` its detail names.
public enum ChatDetailType: String, CaseIterable, Sendable {
    case command, edit, read, search, fetch, other
}

/// What a tool call does, as a person reads its row.
public enum ChatToolKind: String, CaseIterable, Sendable {
    case command, edit, read, search, web, mcp, agent, other
}

/// How a file changes.
public enum ChatChangeKind: String, CaseIterable, Sendable {
    case change, add, delete, move
}

/// What a person decides on a request their agent made.
public enum ChatDecision: String, CaseIterable, Codable, Sendable {
    case allow
    case allowAlways = "allow_always"
    case deny, answer
}

/// A page of a chat's log: the items after the seq asked from, and whether the chat has ended.
public struct ChatPage: Decodable, Equatable, Sendable {
    public let items: [ChatItem]
    public let ended: Bool
}

/// One entry of a chat's log: its place in the log, when it was logged, and what it says. Without
/// its seq, instant or type an entry cannot be placed, so the page fails. Every field a known type
/// writes is read; a body that does not read (a row kept as an older server wrote it, without a
/// field a later one requires, or a number its field cannot hold) is
/// ``Body/undecodable(type:reason:)``, its reason naming the seq, and a type this app does not
/// know is ``Body/unknown(_:)``: neither stops a reader.
public struct ChatItem: Decodable, Equatable, Sendable {
    public let seq: Int64
    public let at: Date
    public let body: Body

    public enum Body: Equatable, Sendable {
        case message(Message)
        case delivered(Delivered)
        case told(Told)
        case answered(Answered)
        case modeSet(ModeSet)
        case modelSet(ModelSet)
        case session(Session)
        case modeChanged(ModeChanged)
        case models(Models)
        case modelChanged(ModelChanged)
        case text(Text)
        case tool(Tool)
        case toolDone(ToolDone)
        case permission(Permission)
        case question(Question)
        case plan(Plan)
        case withdrawn(Withdrawn)
        case retrying(Retrying)
        case compacted(Compacted)
        case interrupted
        case refused(Refused)
        case unreadable(Unreadable)
        case signedOut
        case selfStarted
        case failed(Failed)
        case turnEnded(TurnEnded)
        case undecodable(type: ChatItemType, reason: String)
        case unknown(String)
    }

    private enum CodingKeys: String, CodingKey {
        case seq, at, type
    }

    public init(from decoder: any Decoder) throws {
        let envelope = try decoder.container(keyedBy: CodingKeys.self)
        seq = try envelope.decode(Int64.self, forKey: .seq)
        at = try envelope.decode(Date.self, forKey: .at)
        let type = try envelope.decode(String.self, forKey: .type)
        guard let known = ChatItemType(rawValue: type) else {
            body = .unknown(type)
            return
        }
        do {
            body = try Self.body(known, from: decoder)
        } catch {
            body = .undecodable(type: known, reason: "\(Self.why(error, under: decoder.codingPath)), in the item at seq \(seq)")
        }
    }

    /// Why a body does not read, in words that never carry its text: an error that is not the
    /// decoder's own (a number that does not fit) describes the value it parsed.
    private static func why(_ error: any Error, under item: [any CodingKey]) -> String {
        guard let said = (error as? DecodingError)?.said else { return "it does not read" }
        return "\(SailJSON.field(Array(said.path.dropFirst(item.count)))): \(said.reason)"
    }

    private static func body(_ known: ChatItemType, from decoder: any Decoder) throws -> Body {
        switch known {
        case .message: .message(try Message(from: decoder))
        case .delivered: .delivered(try Delivered(from: decoder))
        case .told: .told(try Told(from: decoder))
        case .answered: .answered(try Answered(from: decoder))
        case .modeSet: .modeSet(try ModeSet(from: decoder))
        case .modelSet: .modelSet(try ModelSet(from: decoder))
        case .session: .session(try Session(from: decoder))
        case .modeChanged: .modeChanged(try ModeChanged(from: decoder))
        case .models: .models(try Models(from: decoder))
        case .modelChanged: .modelChanged(try ModelChanged(from: decoder))
        case .text: .text(try Text(from: decoder))
        case .tool: .tool(try Tool(from: decoder))
        case .toolDone: .toolDone(try ToolDone(from: decoder))
        case .permission: .permission(try Permission(from: decoder))
        case .question: .question(try Question(from: decoder))
        case .plan: .plan(try Plan(from: decoder))
        case .withdrawn: .withdrawn(try Withdrawn(from: decoder))
        case .retrying: .retrying(try Retrying(from: decoder))
        case .compacted: .compacted(try Compacted(from: decoder))
        case .interrupted: .interrupted
        case .refused: .refused(try Refused(from: decoder))
        case .unreadable: .unreadable(try Unreadable(from: decoder))
        case .signedOut: .signedOut
        case .selfStarted: .selfStarted
        case .failed: .failed(try Failed(from: decoder))
        case .turnEnded: .turnEnded(try TurnEnded(from: decoder))
        }
    }
}

extension ChatItem {
    /// What the person said, and the stored paths of the files sent with it; `queued` when said
    /// while a turn was open, so it waits for its end. A message that carries no file has no
    /// `attachments` on the wire.
    public struct Message: Decodable, Equatable, Sendable {
        public let text: String
        public let attachments: [String]
        public let queued: Bool

        public init(text: String, attachments: [String] = [], queued: Bool) {
            self.text = text
            self.attachments = attachments
            self.queued = queued
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            text = try fields.decode(String.self, forKey: .text)
            attachments = try fields.decodeIfPresent([String].self, forKey: .attachments) ?? []
            queued = try fields.decode(Bool.self, forKey: .queued)
        }

        private enum CodingKeys: String, CodingKey {
            case text, attachments, queued
        }
    }

    /// The person's message logged as `message`, which waited for a turn's end, went in.
    public struct Delivered: Decodable, Equatable, Sendable {
        public let message: Int64
    }

    /// What Sail tells the person of the chat, in its own words.
    public struct Told: Decodable, Equatable, Sendable {
        public let words: String
    }

    /// `by` answered the request `request` with `decision`: a denial's own words (`message`), or a
    /// question's `answers`.
    public struct Answered: Decodable, Equatable, Sendable {
        public let request: String
        public let decision: Open<ChatDecision>
        public let message: String?
        public let answers: [Answer]?
        public let by: String
    }

    /// An answer to one question, named by its text: labels of its choices, or the person's own words.
    public struct Answer: Decodable, Equatable, Sendable {
        public let question: String
        public let chosen: [String]
        public let own: String?
    }

    /// `by` put the chat in `mode`, asked of its process as `request`, or, with none to ask, kept
    /// for the next one.
    public struct ModeSet: Decodable, Equatable, Sendable {
        public let mode: String
        public let request: String?
        public let by: String
    }

    /// `by` chose `model` for the chat, one its harness listed, asked of its process as `request`,
    /// or, with none to ask, kept for the next one.
    public struct ModelSet: Decodable, Equatable, Sendable {
        public let model: String
        public let request: String?
        public let by: String
    }

    /// One model a person may choose: the harness's `name` for it, which a choice is asked by, what
    /// a person reads it as where the harness says, what the harness says of it, and the model it
    /// stands for where its name is another's, which is how a ``Session`` names the model answering.
    public struct Model: Codable, Equatable, Sendable {
        public let name: String
        public let label: String?
        public let about: String?
        public let resolved: String?
        public let clipped: Bool

        public init(name: String, label: String?, about: String? = nil, resolved: String? = nil, clipped: Bool = false) {
            self.name = name
            self.label = label
            self.about = about
            self.resolved = resolved
            self.clipped = clipped
        }
    }

    /// The models the chat's sign-in may use, as its harness lists them: said only by a harness
    /// that has models to choose.
    public struct Models: Decodable, Equatable, Sendable {
        public let models: [Model]
    }

    /// The chat answers on `model` from its next turn, by the name its harness lists it as.
    public struct ModelChanged: Decodable, Equatable, Sendable {
        public let model: String
    }

    /// The conversation took a turn: its model and mode where the harness says, and the commands and
    /// skills a person can name in it.
    public struct Session: Decodable, Equatable, Sendable {
        public let model: String?
        public let mode: String?
        public let commands: [String]
        public let skills: [String]
        public let clipped: Bool
    }

    /// The agent is in `mode` now, whoever changed it.
    public struct ModeChanged: Decodable, Equatable, Sendable {
        public let mode: String
        public let clipped: Bool
    }

    /// The agent's text, appended to what it said before or starting a new paragraph; `under` the
    /// tool row of the subagent saying it.
    public struct Text: Decodable, Equatable, Sendable {
        public let under: String?
        public let text: String
        public let newParagraph: Bool
        public let clipped: Bool

        private enum CodingKeys: String, CodingKey {
            case under, text, clipped
            case newParagraph = "new_paragraph"
        }
    }

    /// A tool call began: its row in the plain words of what it does, where the harness gave any,
    /// and what it works on.
    public struct Tool: Decodable, Equatable, Sendable {
        public let under: String?
        public let id: String
        public let kind: Open<ChatToolKind>
        public let words: String?
        public let detail: ChatDetail
        public let clipped: Bool
    }

    /// The tool call `id` came back with `output`, which says why when it `failed`; none where the
    /// call gave back no text, such as an edit, or ended with its turn.
    public struct ToolDone: Decodable, Equatable, Sendable {
        public let under: String?
        public let id: String
        public let output: String?
        public let failed: Bool
        public let clipped: Bool
    }

    /// The agent, or its subagent `agent`, asks to make the call `call`: in its own words, the call
    /// and its words where the harness says them, why where it says, what the call works on, and the
    /// ways to allow it always.
    public struct Permission: Decodable, Equatable, Sendable {
        public let id: String
        public let call: String?
        public let agent: String?
        public let kind: Open<ChatToolKind>
        public let words: String?
        public let reason: String?
        public let detail: ChatDetail
        public let always: [Always]
        public let clipped: Bool
    }

    /// One way to allow a call always: everything choosing it changes, a sentence each.
    public struct Always: Decodable, Equatable, Sendable {
        public let words: [String]
    }

    /// The agent asks a person to choose, one answer to each question.
    public struct Question: Decodable, Equatable, Sendable {
        public let id: String
        public let call: String
        public let questions: [Asked]
    }

    /// One question: its text, its short header, and its choices, one or several.
    public struct Asked: Decodable, Equatable, Sendable {
        public let question: String?
        public let header: String?
        public let choices: [Choice]
        public let multiSelect: Bool
        public let clipped: Bool

        public init(question: String?, header: String? = nil, choices: [Choice], multiSelect: Bool = false, clipped: Bool = false) {
            self.question = question
            self.header = header
            self.choices = choices
            self.multiSelect = multiSelect
            self.clipped = clipped
        }

        private enum CodingKeys: String, CodingKey {
            case question, header, choices, clipped
            case multiSelect = "multi_select"
        }
    }

    /// One choice of a question, and what it means.
    public struct Choice: Decodable, Equatable, Sendable {
        public let label: String?
        public let about: String?
        public let clipped: Bool

        public init(label: String?, about: String? = nil, clipped: Bool = false) {
            self.label = label
            self.about = about
            self.clipped = clipped
        }
    }

    /// The agent asks a person to approve its plan before it changes anything.
    public struct Plan: Decodable, Equatable, Sendable {
        public let id: String
        public let call: String
        public let plan: String
        public let clipped: Bool
    }

    /// The request `id` needs no answer now.
    public struct Withdrawn: Decodable, Equatable, Sendable {
        public let id: String
    }

    /// A request to the model failed with `error`; try `attempt` of `attempts`, after `delayMs`.
    public struct Retrying: Decodable, Equatable, Sendable {
        public let attempt: Int
        public let attempts: Int
        public let delayMs: Int64
        public let error: String?
        public let clipped: Bool

        private enum CodingKeys: String, CodingKey {
            case attempt, attempts, error, clipped
            case delayMs = "delay_ms"
        }
    }

    /// The conversation was compacted from `tokensBefore` tokens to `tokensAfter`.
    public struct Compacted: Decodable, Equatable, Sendable {
        public let trigger: String?
        public let tokensBefore: Int64
        public let tokensAfter: Int64
        public let clipped: Bool

        private enum CodingKeys: String, CodingKey {
            case trigger, clipped
            case tokensBefore = "tokens_before"
            case tokensAfter = "tokens_after"
        }
    }

    /// The harness refused what the host asked of it (`id`, where it names one), in its own words
    /// where it gave any.
    public struct Refused: Decodable, Equatable, Sendable {
        public let id: String?
        public let words: String?
        public let clipped: Bool
    }

    /// The agent asked something no person could be shown whole, so none was asked.
    public struct Unreadable: Decodable, Equatable, Sendable {
        public let tooLarge: Bool
        public let stopped: Bool

        private enum CodingKeys: String, CodingKey {
            case stopped
            case tooLarge = "too_large"
        }
    }

    /// The turn failed, in the harness's words where it gave any, and what came of the login when
    /// that is why.
    public struct Failed: Decodable, Equatable, Sendable {
        public let words: String?
        public let login: ChatLoginOutcome?
        public let clipped: Bool
    }

    /// A turn ended: its cost at API prices where the harness says, its tokens and how long it took.
    public struct TurnEnded: Decodable, Equatable, Sendable {
        public let costUsd: Double?
        public let tokensIn: Int64
        public let tokensOut: Int64
        public let durationMs: Int64

        private enum CodingKeys: String, CodingKey {
            case costUsd = "cost_usd"
            case tokensIn = "tokens_in"
            case tokensOut = "tokens_out"
            case durationMs = "duration_ms"
        }
    }
}

/// What a tool call works on, by its own `type`; a type this app does not know kept by its name.
public enum ChatDetail: Decodable, Equatable, Sendable {
    case command(Command)
    case edit([Change])
    case read(Read)
    case search(Search)
    case fetch(Fetch)
    case other(Other)
    case unknown(String)

    /// A command line run in the workspace's shell, in the `background` when it outlives its turn.
    public struct Command: Decodable, Equatable, Sendable {
        public let line: String?
        public let background: Bool
        public let clipped: Bool
    }

    /// One file's change, of `kind`, moved from `from` when it moves, from `before` to `after`.
    public struct Change: Decodable, Equatable, Sendable {
        public let kind: Open<ChatChangeKind>
        public let path: String?
        public let from: String?
        public let before: String?
        public let after: String?
        public let everywhere: Bool
        public let clipped: Bool
    }

    public struct Read: Decodable, Equatable, Sendable {
        public let path: String?
        public let clipped: Bool
    }

    /// A search for `what`, in `where` when it says.
    public struct Search: Decodable, Equatable, Sendable {
        public let what: String?
        public let `where`: String?
        public let clipped: Bool
    }

    public struct Fetch: Decodable, Equatable, Sendable {
        public let address: String?
        public let clipped: Bool
    }

    /// Any other call: the tool's name where the harness gave it, and its input as text.
    public struct Other: Decodable, Equatable, Sendable {
        public let name: String?
        public let input: String
        public let clipped: Bool
    }

    private enum CodingKeys: String, CodingKey {
        case type, changes
    }

    public init(from decoder: any Decoder) throws {
        let detail = try decoder.container(keyedBy: CodingKeys.self)
        let type = try detail.decode(String.self, forKey: .type)
        guard let known = ChatDetailType(rawValue: type) else {
            self = .unknown(type)
            return
        }
        self = switch known {
        case .command: .command(try Command(from: decoder))
        case .edit: .edit(try detail.decode([Change].self, forKey: .changes))
        case .read: .read(try Read(from: decoder))
        case .search: .search(try Search(from: decoder))
        case .fetch: .fetch(try Fetch(from: decoder))
        case .other: .other(try Other(from: decoder))
        }
    }
}

/// What came of a login when a turn failed for it: refused, out of quota until `resets` where the
/// harness said, or never delivered; another kept by its name.
public enum ChatLoginOutcome: Decodable, Equatable, Sendable {
    case refused
    case limited(resets: String?)
    case undelivered
    case unknown(String)

    private enum CodingKeys: String, CodingKey {
        case type, resets
    }

    public init(from decoder: any Decoder) throws {
        let outcome = try decoder.container(keyedBy: CodingKeys.self)
        self = switch try outcome.decode(String.self, forKey: .type) {
        case "refused": .refused
        case "limited": .limited(resets: try outcome.decodeIfPresent(String.self, forKey: .resets))
        case "undelivered": .undelivered
        case let type: .unknown(type)
        }
    }
}
