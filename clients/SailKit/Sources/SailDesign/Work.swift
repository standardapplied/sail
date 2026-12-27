import Foundation
import SailAPI

/// One button at a card's foot: its words, how much it weighs, the decision it gives, the
/// side it stands on, and what it says while its answer is on its way, the work in an "-ing"
/// word. The one thing to do leads in the primary; saying no is quiet, at the end.
public struct CardButton: Equatable, Sendable {
    public let title: String
    public let kind: ButtonKind
    public let decision: ChatDecision
    public let trailing: Bool
    public let busy: String

    /// `busy`, where none is given, is the decision's (``busy(_:)``).
    public init(title: String, kind: ButtonKind, decision: ChatDecision, trailing: Bool, busy: String? = nil) {
        self.title = title
        self.kind = kind
        self.decision = decision
        self.trailing = trailing
        self.busy = busy ?? Self.busy(decision)
    }

    /// What an answer of `decision` says while it is on its way: Allowing, Denying, Sending.
    public static func busy(_ decision: ChatDecision) -> String {
        switch decision {
        case .allow, .allowAlways: "Allowing"
        case .deny: "Denying"
        case .answer: "Sending"
        }
    }
}

/// What a thread is waiting for, said by its row and its card on the board as its glyph (``Status``), or nothing while nothing is
/// under way. One state at a time, the one that asks most of the person first.
public enum ThreadState: Equatable, Sendable {
    /// Nothing under way, nobody waited on.
    case quiet
    /// The thread's agent has a turn open (`thread.turn`).
    case working
    /// An ask to the person is open, or its task waits on them (`task.needs`).
    case needsYou
    /// An ask to someone else is open, or its task waits on them: their name.
    case waiting(on: String)
    /// Its channel's agents are paused and the thread has one (`channel.agents_paused`).
    case paused
    /// Its task is done.
    case done

    /// The facts of the wire a thread's state is read from, each as WIRE.md names it.
    public struct Facts: Equatable, Sendable {
        /// `thread.turn` is present.
        public let turn: Bool
        /// Whom the thread's open ask is to, when one is open (`ask.to`).
        public let askTo: String?
        /// Whom its task waits on (`task.needs`); nil for "nobody" or no task.
        public let needs: String?
        public let stage: TaskStage?
        /// `thread.agent` is present.
        public let agent: Bool
        public let agentsPaused: Bool

        public init(turn: Bool = false, askTo: String? = nil, needs: String? = nil, stage: TaskStage? = nil, agent: Bool = false, agentsPaused: Bool = false) {
            self.turn = turn
            self.askTo = askTo
            self.needs = needs
            self.stage = stage
            self.agent = agent
            self.agentsPaused = agentsPaused
        }
    }

    /// The state `facts` say to `me`, a person waited on named by `name`: an ask before the task's
    /// own wait, a wait before a pause, a pause before a turn, a turn before a done task.
    public init(_ facts: Facts, me: String, name: (String) -> String) {
        if let waitsOn = facts.askTo ?? facts.needs {
            self = waitsOn == me ? .needsYou : .waiting(on: name(waitsOn))
        } else if facts.agentsPaused, facts.agent {
            self = .paused
        } else if facts.turn {
            self = .working
        } else {
            self = facts.stage == .done ? .done : .quiet
        }
    }

    /// Its word; none while quiet.
    public var said: String? {
        switch self {
        case .quiet: nil
        case .working: "Working"
        case .needsYou: "Needs you"
        case let .waiting(name): "Waits on \(name)"
        case .paused: "Paused"
        case .done: "Done"
        }
    }

    /// Its mark where the conversation still says it beside its word (an agent speaking, ``ThreadStateLabel``; its rows, cards
    /// and header say it as a glyph), in ink, its word saying the rest: the working ink while a turn is open, which pulses as
    /// every wait; the ink with its ring where it needs the person; a hollow tertiary square while it waits on someone else; a
    /// secondary square paused; a tertiary one done; none while quiet.
    public func mark(_ look: Look) -> StateMarkPaint? {
        switch self {
        case .quiet: nil
        case .working: StateMarkPaint(ink: SpinnerInk.working(look).arc)
        case .needsYou: .needsYou(look)
        case .waiting: StateMarkPaint(ink: look.textTertiary, hollow: true)
        case .paused: StateMarkPaint(ink: look.textSecondary)
        case .done: StateMarkPaint(ink: look.textTertiary)
        }
    }

    public var pulses: Bool {
        self == .working
    }

    /// Its word's ink beside its mark: the words that call the person to act in ink; every other state in the tertiary ink.
    public func ink(_ look: Look) -> Tint {
        self == .needsYou ? look.text : look.textTertiary
    }
}

/// What a two-line list row says (`RowStyle.list`): a title with a time at its end, a detail line under it, and before the title
/// the glyph of its state (``Status``), in a slot it may keep empty so the titles of a list stand on one line. A title someone
/// else wrote under that the person has not read is at full weight.
public struct TwoLineRow: Equatable, Sendable {
    public let title: String
    public let time: String
    public let detail: String
    /// Something someone else wrote that the person has not read: its title at full weight.
    public let new: Bool
    /// The glyph before the title and its word, said on hover and to VoiceOver; nil, none.
    public let status: Status?
    /// The row keeps the glyph's slot while it shows none.
    public let keepsGlyphSlot: Bool

    public init(title: String, time: String, detail: String, new: Bool = false, status: Status? = nil, keepsGlyphSlot: Bool = false) {
        self.title = title
        self.time = time
        self.detail = detail
        self.new = new
        self.status = status
        self.keepsGlyphSlot = keepsGlyphSlot
    }

    /// A channel's thread: its title, how long ago its newest message came, that message's author (where it is known: an author not
    /// yet named says no name, the words alone) and words on one line, new while unread, and the one state it leads with (``Status/init(_:stage:)``), its slot kept while it has none. `words` are that
    /// message's as a preview shows them, its mentions named; nil, as the server sent them.
    public static func thread(_ thread: ChannelThread, author: String?, words: String? = nil, state: ThreadState, now: Date) -> Self {
        let stage: TaskStage? = if case let .known(stage)? = thread.task?.stage { stage } else { nil }
        let said = oneLine(words ?? thread.last.text)
        return Self(
            title: ThreadWords.title(thread.title), time: Ago.short(now.timeIntervalSince(thread.last.at)), detail: author.map { "\($0): \(said)" } ?? said, new: thread.isUnread,
            status: Status(state, stage: stage), keepsGlyphSlot: true
        )
    }

    /// Its words for VoiceOver: its title, and its state's word where it shows one.
    public var said: String {
        status.map { "\(title), \($0.said)" } ?? title
    }

    /// `text` on one line, a space where each line of it broke.
    public static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}

/// A two-line row's own measures, inside its row's insets: the title's line over the detail's, the pair centred in the row under
/// its hairline; the glyph's slot, the glyph and a row's inner gap to the title, the glyph centred on the title's line; a row's
/// inner gap before the time.
public enum TwoLineRowMeasure {
    public static let title = TextStyle<TextFace.Sans>.label, time = TextStyle<TextFace.Sans>.micro, detail = TextStyle<TextFace.Sans>.small
    public static let glyphSlot = StatusGlyph.side + RowStyle.gap
    public static let gap = RowStyle.gap
}

/// What an inbox item's row says (the Inbox's side panel): its kind's glyph (none for a kind this client does not know, its slot
/// kept), its thread's title on one line (its own words where the thread has none) and how long ago it came; under it, in quiet ink,
/// its own words where the title is its thread's, its channel and, while it is snoozed, until when. Snoozed, the whole row is quiet.
public struct InboxLine: Equatable, Sendable {
    public let status: Status?
    public let title: String
    public let text: String
    public let channel: String
    public let snoozed: Snoozed?
    public let time: String
    /// Whether the title is its thread's, its own words then said under it.
    private let titled: Bool

    public init(kind: InboxKind?, thread: String?, text: String, channel: String, snoozed: Snoozed?, time: String) {
        status = kind.map(Status.init)
        let text = TwoLineRow.oneLine(text), thread = TwoLineRow.oneLine(thread ?? "")
        titled = !thread.isEmpty
        title = titled ? thread : text
        self.text = text
        self.channel = channel
        self.snoozed = snoozed
        self.time = time
    }

    /// Its second line in quiet ink (DESIGN-SYSTEM.md section 6, Inbox: `# channel · words`): its channel, its words where the title
    /// is its thread's, and until when it is snoozed.
    public var place: String {
        ([ChannelRow.sign + " " + channel, titled ? text : nil, snoozed?.until].compactMap(\.self)).joined(separator: " · ")
    }

    /// Its words for the drive and for VoiceOver: its title, its own words, its channel, its kind's word and while snoozed until when,
    /// each once; its time is said apart.
    public var said: String {
        ([title, titled ? text : nil, ChannelRow.sign + " " + channel, status?.said, snoozed?.said].compactMap(\.self)).joined(separator: " · ")
    }

    /// Until when an inbox item is snoozed (`inbox_item.snoozed_until`): the next reply in its thread, or a time, in words.
    public enum Snoozed: Equatable, Sendable {
        case nextReply
        case until(String)

        /// As its row folds it after its channel, under the Snoozed head.
        public var until: String {
            switch self {
            case .nextReply: "until the next reply"
            case let .until(time): "until \(time)"
            }
        }

        /// As it is said by itself.
        public var said: String {
            "Snoozed " + until
        }
    }
}

extension InboxKind {
    /// What it asks, in words.
    public var said: String {
        switch self {
        case .ask: "Question"
        case .approval: "Approval"
        case .limit: "Limit reached"
        case .review: "Review"
        case .waits: "Waiting on you"
        case .mention: "Mention"
        case .agentPaused: "Agent paused"
        }
    }
}

extension TaskStage {
    /// Its column's name on the board.
    public var said: String {
        switch self {
        case .ready: "Ready"
        case .inProgress: "In progress"
        case .inReview: "In review"
        case .done: "Done"
        case .dropped: "Dropped"
        }
    }
}

/// How long an inbox item is put away, as its menu offers it.
public enum Snooze: CaseIterable, Sendable {
    case hour, tomorrow, nextReply

    public var title: String {
        switch self {
        case .hour: "Snooze for an hour"
        case .tomorrow: "Snooze until tomorrow"
        case .nextReply: "Snooze until the next reply"
        }
    }
}

/// What a card on a board says: its thread's title, who has claimed its task, and its thread's state, of which it shows its agent's.
public struct BoardCardFacts: Equatable, Sendable {
    public let title: String
    /// Who claimed it, as a person is named or an agent for its person ("Claude, for Ada"); nil,
    /// unclaimed.
    public let claimant: String?
    public let state: ThreadState

    public init(title: String, claimant: String?, state: ThreadState) {
        self.title = title
        self.claimant = claimant
        self.state = state
    }

    /// Its claim in words.
    public var claim: String {
        claimant ?? "Unclaimed"
    }

    /// The glyph at its trailing top: its agent's state alone, as its column says its stage; nil while its agent is at rest.
    public var status: Status? {
        Status(state, stage: nil)
    }
}

/// What a card on a board is doing: chosen (where the keys are too: they move the choice, as in a
/// list), under the pointer, pressed, or waiting for the server to take its move.
public struct BoardCardState: Equatable, Sendable {
    public var chosen = false
    public var hovered = false
    public var pressed = false
    public var pending = false

    public init(chosen: Bool = false, hovered: Bool = false, pressed: Bool = false, pending: Bool = false) {
        self.chosen = chosen
        self.hovered = hovered
        self.pressed = pressed
        self.pending = pending
    }
}

/// How a card on a board is drawn: a box in a box's corners on paper, edged as something you act
/// on, filled as a row is: the hover fill under the pointer, the chosen tile, the pressed fill
/// while pressed, never at rest; its title at full weight chosen or under the pointer. While its
/// move is pending it is dimmed and answers neither the pointer nor a press.
public struct BoardCardPaint: Equatable, Sendable {
    public let fill: Tint?
    public let edge: Tint
    public let strong: Bool
    public let opacity: Double

    public init(_ state: BoardCardState, look: Look) {
        let live = !state.pending
        fill = live && state.pressed ? look.fillPressed : state.chosen ? look.fillChosen : live && state.hovered ? look.fillHover : nil
        edge = look.separatorStrong
        strong = state.chosen || live && state.hovered
        opacity = live ? 1 : Look.dim
    }
}

/// A card on a board's own measures: a card's padding inside its hairline, its title on at most
/// `titleLines` lines over its foot, a row's inner gap between them; its agent's glyph at its
/// trailing top, a row's inner gap after its title's lines; its claim at the foot's start.
public enum BoardCardMeasure {
    public static let padding = Look.Space.m, between = Look.Space.s, radius = Look.Corner.box, glyphGap = RowStyle.gap
    public static let title = TextStyle<TextFace.Sans>.label, foot = TextStyle<TextFace.Sans>.small
    /// A title longer than two lines is cut at its end: a board shows many cards, and the thread
    /// says the rest.
    public static let titleLines = 2
}

/// An agent's ask as its card says it: who asks for whom and what for, what it asks, the buttons
/// its answer may press (none for anyone but whom it asks), where it stands, why the server did
/// not take this Mac's last answer, and whether an answer can be sent now (not while its thread is
/// being read): its buttons and choices take no press until it can. A company agent's ask for leave that a card can say whole
/// carries it as well (``ApprovalFacts``), which a screen may draw in place of its words; its buttons stay the ask's.
public struct AskFacts: Equatable, Sendable {
    public let about: String
    public let body: AskBody
    public let buttons: [CardButton]
    public let state: AskState
    public let refused: String?
    public let answerable: Bool
    public let approval: ApprovalFacts?

    public init(
        about: String, body: AskBody, buttons: [CardButton], state: AskState, refused: String? = nil, answerable: Bool = true, approval: ApprovalFacts? = nil
    ) {
        self.about = about
        self.body = body
        self.buttons = buttons
        self.state = state
        self.refused = refused
        self.answerable = answerable
        self.approval = approval
    }

    /// The same ask, standing as `state` says.
    public func standing(_ state: AskState) -> Self {
        Self(about: about, body: body, buttons: buttons, state: state, refused: refused, answerable: answerable, approval: approval)
    }

    /// The same ask as `other`'s card asks it: who, what and the buttons alike, whatever it stands at.
    public func asks(as other: Self) -> Bool {
        about == other.about && body == other.body && buttons == other.buttons
    }
}

/// What an ask asks: a permission's or a plan's words in plain words (`ask.question`), or a
/// question's questions (`ask.request.questions`), each answered by choosing one of its choices,
/// several, or the person's own words.
public enum AskBody: Equatable, Sendable {
    case words(String)
    case questions([ChatItem.Asked])
}

/// Where an ask stands, the same for everyone who reads its thread: open; open with this Mac's
/// answer on its way; answered, or withdrawn, each said in a sentence.
public enum AskState: Equatable, Sendable {
    case open
    case sending(ChatDecision)
    case answered(String)
    case withdrawn(String)

    /// It still waits for an answer: its buttons show.
    public var open: Bool {
        switch self {
        case .open, .sending: true
        case .answered, .withdrawn: false
        }
    }
}

/// How an ask's card is drawn (DESIGN-SYSTEM.md section 1, principles 4 and 5): the design's approval card, a box on the well in
/// the line, open or closed; its head, who asks for whom and what for, in ink while it waits for the person and quiet once closed.
public struct AskCardPaint: Equatable, Sendable {
    public let edge: Tint
    public let head: Tint

    public init(_ state: AskState, look: Look) {
        edge = look.separator
        head = state.open ? look.text : look.textTertiary
    }
}

/// An ask's card's measures: a chat card's padding, corner and head; its question in the
/// conversation's style, strong; a question's header in the small style, semibold, the question a
/// cluster's gap under it and a question a section's gap under the one before; its choices a group's
/// gap under their question and a cluster's gap apart; its sentence once closed in the small style;
/// its buttons a row of controls apart, under a group's gap, wrapping where the card is too narrow.
public enum AskCardMeasure {
    public static let padding = Look.Space.m, radius = Look.Corner.box
    /// Its head: who asks for whom and what for, in the strong label, wrapping whole; the body a cluster's gap and a half under it.
    public static let head = TextStyle<TextFace.Sans>.labelStrong, headGap = ConversationMeasure.cardHead.gap
    public static let question = TextStyle<TextFace.Sans>.body.weighted(.semibold), said = TextStyle<TextFace.Sans>.small
    public static let header = TextStyle<TextFace.Sans>.small.weighted(.semibold)
    public static let footGap = Look.Space.m, buttonGap = Look.Space.s
    public static let questionGap = Look.Space.xl, headerGap = Look.Space.xs, choicesGap = Look.Space.s, choiceGap = Look.Space.xs
}
