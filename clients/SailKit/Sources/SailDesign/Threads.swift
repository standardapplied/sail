import Foundation
import SailAPI

/// The words a thread's screens say, each once.
public enum ThreadWords {
    /// A restricted thread's lock, on hover.
    public static let restricted = "Only its participants can read this thread"
    /// Where the person's unread messages begin.
    public static let new = "New"
    /// A thread started with no title, which the server keeps as none (`""`), as the app names it: "an untitled thread", as the
    /// server's own sentences say one.
    public static let untitled = "Untitled thread"
    /// The members button's tooltip, and what its menu says after a person's name and an agent's.
    public static let members = "People and agents", directs = "Directs the agents", comments = "Comments", working = "Working"
    /// After an agent's name in that menu while it waits behind the open turn: the one that runs next, and each after it.
    public static let next = "Next", queued = "Queued"
    /// The tag after a person's name on a message the thread's agents were not given.
    public static let comment = "Comment · agents don’t see this"
    /// What a queued agent's row offers, and each said, off, while it is under way.
    public static let runNow = "Run now", remove = "Remove", startingNow = "Starting", removing = "Removing"

    /// A queued agent's row above the composer: the agent that runs next and the start of the message it will answer, "Codex is
    /// next: “review the change”"; each agent after it, "Then Antigravity: “…”"; the agent alone where the message has no words.
    public static func queued(_ agent: String, first: Bool, answering words: String) -> String {
        let lead = first ? "\(agent) is next" : "Then \(agent)"
        return words.isEmpty ? lead : "\(lead): “\(words)”"
    }

    /// A run now, or a removal, whose answer never came: the server may have done it, and the same button asks again.
    public static func notKnown(_ offer: QueueOffer, _ agent: String) -> String {
        switch offer {
        case .runNow: "Not known whether \(agent) was started. \(runNow) asks again."
        case .remove: "Not known whether \(agent) was removed. \(remove) asks again."
        }
    }

    /// A thread's `title` as every place that names the thread shows it: its row, its header, its card, the jump field, its
    /// sandbox's head in Terminals; ``untitled`` where it has none. The server makes a title from a message's first line and leaves
    /// the Markdown marks inside it (`**Morning briefing:** …`), which no title draws: they are read away
    /// (``InlineMarkdown/plain(_:)``), and a title that is only marks is said as written.
    public static func title(_ title: String) -> String {
        if title.allSatisfy(\.isWhitespace) { return untitled }
        let plain = InlineMarkdown.plain(title)
        return plain.allSatisfy(\.isWhitespace) ? title : plain
    }

    /// An agent's folded work (`message.steps`): how long it worked, in the units an age is said in
    /// (``Ago/span(_:)``), and how many steps it took, "Worked for 6 min, 14 steps".
    public static func worked(steps: Int, seconds: Double) -> String {
        "Worked for \(Ago.span(seconds)), \(steps) \(steps == 1 ? "step" : "steps")"
    }

    /// An agent's folded work on the phone's one line: "14 steps · 2 min"; the time unsaid where the turn took none.
    public static func folded(steps: Int, seconds: Double) -> String {
        let counted = "\(steps) \(steps == 1 ? "step" : "steps")"
        return seconds.rounded(.down) >= 1 ? counted + " · " + Ago.span(seconds) : counted
    }

    /// A day's name where a conversation turns to it: "Today", "Yesterday", the weekday and date within this year, the year too
    /// before it. `start` is the day's first moment in `calendar`.
    public static func day(_ start: Date, now: Date, calendar: Calendar) -> String {
        let today = calendar.startOfDay(for: now)
        if start == today { return "Today" }
        if calendar.date(byAdding: .day, value: -1, to: today) == start { return "Yesterday" }
        var style = Date.FormatStyle(calendar: calendar).weekday(.abbreviated).day().month(.abbreviated)
        if !calendar.isDate(start, equalTo: today, toGranularity: .year) { style = style.year() }
        return start.formatted(style)
    }

    /// What a thread's composer says before the person writes.
    public static let reply = "Reply", firstMessage = "Write the first message"

    /// The phone's placeholder in every thread: its box is one line at rest, which the Mac's longer words (who hears a plain message)
    /// would wrap. They stay the field's spoken label.
    public static let compactMessage = "Message"

    /// The composer's placeholder in a thread of the channel named `channel`: "Message # sail".
    public static func message(_ channel: String) -> String {
        "Message # " + channel
    }

    /// The composer's placeholder in a thread whose agent, named `agent`, hears what the person writes: "Message Claude Code, or
    /// @ someone else".
    /// The composer's placeholder in a thread no agent takes part in, of a channel named `channel` with no default agent, for
    /// a person whose mention brings one in: "Message # sail, or @ an agent to bring one in".
    public static func message(_ channel: String, bringsAgent: Bool) -> String {
        bringsAgent ? "\(message(channel)), or @ an agent to bring one in" : message(channel)
    }

    public static func message(agent: String) -> String {
        "Message \(agent), or @ someone else"
    }

    /// The composer's placeholder for a new thread of the channel named `channel` whose default agent is named `agent`: "Message
    /// # sail. Claude Code answers, or @ someone else".
    public static func firstMessage(_ channel: String, agent: String) -> String {
        "\(message(channel)). \(agent) answers, or @ someone else"
    }

    /// Over the composer of a thread whose agent the person may not direct: why it offers no Queue and no Stop, and that the
    /// server hands the agent nothing they write.
    public static let commentsOnly = "Only this thread’s owner directs its agent. Your reply is a comment, and the agent does not see it."
    /// Over the composer while its words name an agent the person may not add to the thread: the server's own words for it.
    public static let ownerAddsAgents = "Only this thread’s owner adds an agent to it. Ask them to, or start a thread of your own."

    /// A new thread's title field, which it may go without.
    public static let title = "Title (optional)"
    /// The thread pane when its thread is gone: removed, or no longer the person's to read.
    public static let gone = "This thread is gone"
    /// The thread pane when its read failed.
    public static let unread = "Sail can’t read this thread"
    /// A thread's Terminal and Files before it has a sandbox.
    public static let noSandbox = "No sandbox yet", noSandboxBody = "Terminal and Files come with the thread’s sandbox."
    /// What its owner's Terminal and Files offer before it has one, and after it failed.
    public static let startSandbox = "Start sandbox"
    /// Its owner's Start sandbox while the start is on its way.
    public static let startingWord = "Starting"
    /// A thread's Terminal and Files while its sandbox is being made or started.
    public static let startingSandbox = "Starting this thread’s sandbox", startingSandboxBody = "Terminal and Files open once it runs."
    /// A thread's Files while its sandbox is stopped, and its Terminal made before it stopped: a Terminal a person opens starts it.
    public static let sandboxStopped = "This thread’s sandbox is stopped", sandboxStoppedBody = "Start it to open its Files."
    public static let sandboxStoppedTerminalBody = "Start it to reconnect its Terminal."
    /// A thread's Terminal and Files when its sandbox's last make or start failed, said over why, to its owner.
    public static let couldNotStart = "Couldn’t start"
    /// A start of a thread's sandbox whose answer never came: the server may have begun it.
    public static let notKnownStartedSandbox = "Not known whether it started. Start sandbox asks again."
    /// Why the band's button for `part` does nothing while Sail no longer asks the server, on hover: the connection's word where it
    /// has one ("Terminal: signed out", "Terminal: update Sail"), else that Sail is not connected.
    public static func notConnected(_ part: ThreadPart, _ word: String?) -> String {
        "\(part.said): " + (word.map { $0.prefix(1).lowercased() + $0.dropFirst() } ?? "not connected")
    }

    /// What the header's glyph is to VoiceOver; its state's word is its value.
    public static let status = "Status"
    /// A drawer's close, and its way back where it took the conversation's place.
    public static let close = "Close", backToConversation = "Back to the conversation"
    /// The Terminal drawer's button that makes it take the whole canvas, and puts it back.
    public static let expandTerminal = "Expand terminal", collapseTerminal = "Collapse terminal"

    /// A session of the person's in a thread's sandbox as the Terminal drawer's header and Terminals' side panel say it: the title
    /// its owner gave it, else what it runs (``runs(_:)``).
    public static func session(_ session: ThreadSession) -> String {
        session.title ?? runs(session)
    }

    /// What a session runs: the harness, by the name a person reads, or Shell.
    public static func runs(_ session: ThreadSession) -> String {
        session.agent.map { EnvironmentWords.agent($0.harness) } ?? shell
    }

    /// A session as the Terminal drawer's session menu says it, read as it opens: what it runs and how long ago it was opened,
    /// "Claude Code · 3 h".
    public static func session(_ session: ThreadSession, now: Date) -> String {
        "\(Self.session(session)) · \(Ago.short(now.timeIntervalSince(session.createdAt)))"
    }

    /// A session that runs no harness; the session menu's last row, which opens a new shell; and a session another client holds.
    public static let shell = "Shell", newTerminal = "New terminal", openElsewhere = "Open elsewhere"
    /// What VoiceOver calls the Terminal drawer's session button, whose value is the session shown; and what the button says while
    /// none is shown and the menu offers the person's sessions.
    public static let terminalSession = "Terminal session", chooseSession = "Choose a session"
    /// A session chosen in the Terminal drawer that ended before it was opened, and what Try again then does.
    public static let sessionEnded = "This session ended"
    public static let sessionEndedBody = "Try again opens the terminal you last had open here, else your newest one not open elsewhere."
    /// The same, where one session was chosen by name (Terminals' side panel): what is true there and what works.
    public static let chosenSessionEndedBody = "Choose another of this thread’s sessions, open a new terminal in it, or open the thread."
    /// A session chosen in the Terminal drawer that could not be opened, over why.
    public static let sessionRefused = "Sail can’t open this session"
    /// Every terminal of the person's in a thread's sandbox held by another client, so the drawer opened none.
    public static let heldElsewhere = "Your terminals here are open elsewhere"
    public static let heldElsewhereBody = "Choose one from the session menu above to bring it here, or open a new terminal."

    /// The band's ⋯ while a thread is open: what the person may do with it.
    public static let more = "More"

    /// What VoiceOver calls the divider that drags `pane`'s width: "Files width".
    public static func width(of pane: String) -> String {
        "\(pane) width"
    }

    /// A thread's Files whose first ticket was refused or could not be asked, over why.
    public static let filesRefused = "Sail can’t open this thread’s files"
    /// Why a thread's file with unsaved text cannot be saved now, while it is kept past its thread, in its line.
    public static let keptSignedOut = "Signed out. Your changes are kept here until you sign in again."
    public static let keptNotConnected = "Not connected to this thread’s sandbox. Your changes are kept here."
    public static let keptGone = "This thread or its sandbox is gone. Your changes are kept here: copy them before you close the file."
    public static let keptChanged = "This thread’s sandbox changed while you were away. Your changes are kept here: copy them before you close the file."
    /// What a file over a thread's tree offers, putting it behind the tree with its text kept.
    public static let showFiles = "Show files"
    /// A new thread's row in its channel's list while the server has not answered, or did not take it.
    public static let starting = "Starting", notStarted = "Not started"
    /// What such a row offers: to ask again for one that may be started, to let go of one that was not.
    public static let askAgain = "Ask again", discard = "Discard"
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

/// A part of a thread (MODEL, threads rule 5): its conversation, always there, and its owner's Files and Terminal, each a drawer at
/// the conversation's trailing side.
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

    /// The width its drawer is dragged within; nil for the conversation, which takes what the drawers leave.
    public var drawer: PaneWidth? {
        switch self {
        case .conversation: nil
        case .files: ThreadDrawers.files
        case .terminal: ThreadDrawers.terminal
        }
    }
}

/// Why a thread's Files and Terminal cannot be opened: Sail no longer asks the server (signed out, an update needed, stopped),
/// with the connection's word where it has one. A thread with no sandbox yet, or one starting, stopped or failed, opens them:
/// its owner's drawer says the sandbox's state and offers its start.
public enum ThreadPartsOff: Equatable, Sendable {
    case notConnected(String?)

    /// Why `part`'s button is off, on hover.
    public func said(_ part: ThreadPart) -> String {
        switch self {
        case let .notConnected(word): ThreadWords.notConnected(part, word)
        }
    }
}

/// Where a thread's conversation and its open drawers stand across its pane (``ThreadDrawers/laid(width:open:chosen:)``): the
/// conversation's width from the leading edge, each drawer shown from the conversation outward with its width, and the drawer that
/// stands in the conversation's place, if one does. A drawer open but not among them is set aside while there is no room for it.
public struct ThreadLaid: Equatable, Sendable {
    public struct Drawer: Equatable, Sendable {
        public let part: ThreadPart
        public let width: Double

        public init(_ part: ThreadPart, _ width: Double) {
            self.part = part
            self.width = width
        }
    }

    public let conversation: Double
    public let drawers: [Drawer]
    public let inPlace: ThreadPart?

    public init(conversation: Double, drawers: [Drawer], inPlace: ThreadPart? = nil) {
        self.conversation = conversation
        self.drawers = drawers
        self.inPlace = inPlace
    }

    /// Whether `part`'s drawer shows, beside the conversation or in its place.
    public func shows(_ part: ThreadPart) -> Bool {
        drawers.contains { $0.part == part }
    }

    /// How far `part`'s drawer stands from the pane's leading edge, and how wide it is; nil while it does not show.
    public func span(of part: ThreadPart) -> (start: Double, width: Double)? {
        var start = conversation
        for drawer in drawers {
            if drawer.part == part { return (start, drawer.width) }
            start += drawer.width
        }
        return nil
    }
}

/// A thread's drawers, Files and Terminal (DESIGN-SYSTEM.md section 4.5): closed until the person opens them, both open at once
/// where there is room, Files nearer the conversation and Terminal at the far edge, edge to edge at single hairlines. Each is
/// dragged within its own width (``ThreadPart/drawer``); Files want a tree and a file's useful width, Terminal a terminal's. The
/// conversation never goes under ``conversationLeast``: the drawers shrink to their leasts first, the one opened first giving way
/// first; then the one opened last stands beside the conversation alone, the other set aside while there is no room for it; then
/// it stands in the conversation's place. The threads beside the thread give way before any of that (``wants(_:)``).
public enum ThreadDrawers {
    /// The least the conversation is laid at beside a drawer: a reading column and its composer.
    public static let conversationLeast = 360.0
    public static let files = PaneWidth(least: 280, standard: 360, most: 720)
    public static let terminal = PaneWidth(least: 360, standard: 520, most: 1200)
    /// The drawers from the conversation outward.
    public static let order: [ThreadPart] = [.files, .terminal]
    /// How far a drawer slides in from as it opens.
    public static let slide = Look.Space.l

    /// Where the conversation and the drawers `open` (in the order they were opened, the newest last) stand in a pane `width`
    /// wide, each drawer at the width `chosen` for it (its standard where none is), clamped to its own.
    public static func laid(width: Double, open: [ThreadPart], chosen: [ThreadPart: Double] = [:]) -> ThreadLaid {
        let open = open.filter { $0.drawer != nil }
        guard let last = open.last else { return ThreadLaid(conversation: width, drawers: []) }
        for shown in open.count > 1 ? [open, [last]] : [open] {
            let spans = shown.compactMap(\.drawer)
            guard conversationLeast + spans.map(\.least).reduce(0, +) <= width else { continue }
            var widths = zip(shown, spans).map { part, span in span.clamped(chosen[part] ?? span.standard) }
            var over = widths.reduce(0, +) + conversationLeast - width
            for index in widths.indices where over > 0 {
                let given = min(over, widths[index] - spans[index].least)
                widths[index] -= given
                over -= given
            }
            let drawers = order.compactMap { part in shown.firstIndex(of: part).map { ThreadLaid.Drawer(part, widths[$0]) } }
            return ThreadLaid(conversation: width - widths.reduce(0, +), drawers: drawers)
        }
        return ThreadLaid(conversation: 0, drawers: [ThreadLaid.Drawer(last, width)], inPlace: last)
    }

    /// The room the thread wants for the drawers `open` to stand beside its conversation, the most first: all of them at their
    /// leasts, then the one opened last alone; none while none is open. The threads give way down to their least for the first of
    /// these that their giving way makes room for.
    public static func wants(_ open: [ThreadPart]) -> [Double] {
        let open = open.compactMap(\.drawer)
        guard let last = open.last else { return [] }
        let all = conversationLeast + open.map(\.least).reduce(0, +)
        return open.count > 1 ? [all, conversationLeast + last.least] : [all]
    }
}

/// Who is in a thread, as its header's members button counts them and its menu lists them: the people who take part, the person
/// reading first, each said to direct the thread's agents or to comment while it has one (MODEL.md, threads rule 7: a reply by
/// someone who may not direct an agent is a comment the agent never hears); then its agents, the one whose turn is open said to be
/// working, the one that runs after it next, and each that waits behind that one queued.
public struct ThreadMembers: Equatable, Sendable {
    public struct Person: Equatable, Sendable {
        /// Their id, as the thread names them.
        public let id: String?
        public let name: String
        public let you: Bool
        /// Whether their replies direct the thread's agents; nil while it has none, where nothing is said.
        public let directs: Bool?

        public init(id: String? = nil, name: String, you: Bool = false, directs: Bool? = nil) {
            self.id = id
            self.name = name
            self.you = you
            self.directs = directs
        }

        /// What the menu says after their name.
        public var said: String? {
            directs.map { $0 ? ThreadWords.directs : ThreadWords.comments }
        }
    }

    public struct Agent: Equatable, Sendable {
        /// What an agent that is not idle is doing: its turn is open, it runs next, or it waits behind the one that does.
        public enum State: Equatable, Sendable {
            case working, next, queued
        }

        /// Its id, as the thread names it: a harness's, or a company agent's routine's.
        public let id: String?
        public let name: String
        /// Nil, idle: nothing is said.
        public let state: State?

        public init(id: String? = nil, name: String, state: State? = nil) {
            self.id = id
            self.name = name
            self.state = state
        }

        /// What the menu says after its name.
        public var said: String? {
            switch state {
            case .working: ThreadWords.working
            case .next: ThreadWords.next
            case .queued: ThreadWords.queued
            case nil: nil
            }
        }
    }

    public let people: [Person]
    public let agents: [Agent]

    public init(people: [Person], agents: [Agent] = []) {
        self.people = people
        self.agents = agents
    }

    /// Everyone in it, people and agents: what its button says.
    public var count: Int {
        people.count + agents.count
    }
}

/// What a person may do with an agent that waits behind a thread's open turn.
public enum QueueOffer: String, CaseIterable, Equatable, Sendable {
    /// Stop the open turn and run the agent now.
    case runNow
    /// Take the agent out of the queue: it is not handed what waits for it.
    case remove

    public var title: String {
        switch self {
        case .runNow: ThreadWords.runNow
        case .remove: ThreadWords.remove
        }
    }

    /// Its button's words while it is under way.
    public var underWay: String {
        switch self {
        case .runNow: ThreadWords.startingNow
        case .remove: ThreadWords.removing
        }
    }
}

/// An agent that waits behind a thread's open turn, as its row above the composer says it: the agent, by its id; the row's words
/// (``ThreadWords/queued(_:first:answering:)``); what the person may do with it, nothing for someone who may not direct it; the
/// one of those under way, when both are off; whether they can be pressed now (the thread takes writes); and what became of the
/// last one that failed, in the server's words or that it is not known.
public struct ThreadQueueRow: Equatable, Sendable, Identifiable {
    public let agent: String
    public let words: String
    public let offers: [QueueOffer]
    public let underWay: QueueOffer?
    public let free: Bool
    public let failed: String?

    public init(agent: String, words: String, offers: [QueueOffer] = [], underWay: QueueOffer? = nil, free: Bool = true, failed: String? = nil) {
        self.agent = agent
        self.words = words
        self.offers = offers
        self.underWay = underWay
        self.free = free
        self.failed = failed
    }

    public var id: String {
        agent
    }

    /// Its words for VoiceOver: what it says, and what became of the last thing asked of it.
    public var said: String {
        [words, underWay?.underWay, failed].compactMap(\.self).joined(separator: ", ")
    }
}

/// A queued agent's row (DESIGN-SYSTEM.md section 5, Composer, "Queue row"): 36 tall in a dashed hairline at a panel's corner,
/// its glyph a group's gap inside it and a row's gap before its words in the label style, its quiet small buttons a cluster's
/// gap apart, ending a cluster's gap inside the box as a button stands in a card's corner; rows a cluster's gap apart, the last a
/// row's gap over the composer; what failed under its words in the small style, a row's gap over the box's foot.
public enum ThreadQueueMeasure {
    public static let row = 36.0, padding = Look.Space.m, glyph = StatusGlyph.side, glyphGap = RowStyle.gap
    public static let words = TextStyle<TextFace.Sans>.label, failed = TextStyle<TextFace.Sans>.small, failedFoot = Look.Space.s
    public static let buttonGap = Look.Space.xs, buttonsEnd = Look.Space.xs, between = Look.Space.xs, foot = Look.Space.s
    public static let radius = Look.Corner.panel, dash = EmptyTilePaint.dash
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

    /// The parts it opens as drawers beside the conversation, its owner's Terminal and Files; none for anyone else.
    public var drawers: [ThreadPart] {
        parts.filter { $0 != .conversation }
    }
}

/// A thread's header line over its conversation: a bar as tall as a channel's header, so its hairline meets the drawers'; its state's
/// glyph at a channel header's edge, a group's gap before its words in the small style; a restricted thread's lock a mark's gap after
/// them. Each drawer's header is a bar of the same height: its name in the label style, strong, a group's gap in from its edges; the
/// template's words in the label style a group's gap after it; its small square buttons a cluster's gap apart at its end.
public enum ThreadHeaderMeasure {
    public static let height = ChannelHeaderMeasure.height
    public static let leading = ChannelHeaderMeasure.leading, trailing = ChannelHeaderMeasure.trailing
    public static let words = TextStyle<TextFace.Sans>.small
    public static let glyph = StatusGlyph.side, glyphGap = Look.Space.m
    public static let lock = ButtonSize.mark, lockGap = ButtonSize.markGap
    public static let control = ButtonSize.small, controlGap = Look.Space.xs, gap = Look.Space.m
    public static let name = TextStyle<TextFace.Sans>.label.weighted(.semibold), standing = TextStyle<TextFace.Sans>.label
    public static let sideInset = Look.Space.m
}

/// One row of a thread's conversation as its row draws it.
public enum MessageFacts: Equatable, Sendable {
    /// Someone else's message, `at` the time it came, a person's or an agent's: its words are Markdown; under its author's
    /// name unless it follows one of theirs (`grouped`).
    case said(by: Author, at: String, text: String, grouped: Bool)
    /// The person's own message, as its sending stands, `at` the time it came (or was sent): its words Markdown, as
    /// everyone's are, under the person's own name unless it follows one of theirs (`grouped`).
    case mine(by: String, at: String, text: String, sending: Sending, grouped: Bool)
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
        case let .said(_, _, _, grouped), let .speaking(_, _, grouped), let .mine(_, _, _, _, grouped): grouped
        case .steps, .line, .new: false
        }
    }
}

/// The quiet divider a routine's wake is drawn as (WIRE.md section 4v, K3f), centred between hairlines as a day's name is, on one
/// line: what woke it with that trigger's label, "Woke on schedule · weekdays 08:30", "Woke on a new thread in # sales", "Woke on
/// request · Uday"; the note's own `text` where it names no label or a trigger this client does not know, and the trigger's words
/// alone where it has no text either. On the first line of a day it joins that day's name, short enough to stay one line: a
/// schedule's or a request's label is left out ("Today · woke on schedule"), an event's, which is what woke it, kept. Where the
/// routine checked quietly before this wake, one quiet line stands over it, "6 quiet checks since Friday" (WIRE.md 4zh, O1).
public struct WakeDivider: Equatable, Sendable {
    /// Its words standing alone.
    public let words: String
    /// The quiet checks folded before the wake, in words (``RoutineWords/quiet(_:now:calendar:)``); nil where there were none.
    public let quiet: String?
    /// Its words after a day's name: its own phrase lower-cased at its start, the note's text as it came.
    private let joined: String

    public init(_ woke: ChannelMessage.Woke, text: String, quiet: String? = nil) {
        self.quiet = quiet
        let label = woke.label.flatMap { $0.isEmpty ? nil : $0 }
        let own: (alone: String, short: String)? = switch (woke.trigger, label) {
        case let (.known(.schedule)?, label?): ("Woke on schedule · \(label)", "Woke on schedule")
        case let (.known(.event)?, label?): ("Woke on \(label)", "Woke on \(label)")
        case let (.known(.manual)?, label?): ("Woke on request · \(label)", "Woke on request")
        case (.known(.schedule)?, nil) where text.isEmpty: ("Woke on schedule", "Woke on schedule")
        case (.known(.manual)?, nil) where text.isEmpty: ("Woke on request", "Woke on request")
        case (_, _) where text.isEmpty: ("Woke", "Woke")
        default: nil
        }
        words = own?.alone ?? text
        joined = own.map { $0.short.prefix(1).lowercased() + $0.short.dropFirst() } ?? text
    }

    /// Its words after `day`, the name of the day it opens.
    public func after(day: String) -> String {
        day + " · " + joined
    }
}

/// A conversation row's measures: its author's name strong, a comment's tag and the time in the micro style each a row's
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
    /// The author's column (the gallery's thread): their 28 avatar beside the name's line, the message's words 12 after it.
    public static let avatar = Look.Size.avatar, avatarGap = Look.Space.m
    /// An agent's words stand in a well (DESIGN-SYSTEM.md section 1, principle 4): a box's corner, a card's padding.
    public static let well = (padding: Look.Space.m, radius: Look.Corner.box)
    /// A comment's tag after its author's name (DESIGN-SYSTEM.md section 5, Message row): its words in the small style, 6 pt
    /// inside a hairline box 18 tall at a mark's corner, a row's gap after the name and before the time.
    public static let tag = TextStyle<TextFace.Sans>.small, tagPadding = 6.0, tagHeight = 18.0, tagRadius = Look.Corner.mark

    /// How far a row stands under the one before it: a block's gap within one author's run, a
    /// row's gap otherwise.
    public static func above(_ facts: MessageFacts) -> Double {
        facts.grouped ? ConversationMeasure.blockGap : ConversationMeasure.gap
    }
}

/// The words of a thread's sandbox stopped and deleted by its owner from the thread (V8 rule 16), each once.
public enum SandboxWords {
    /// The band's ⋯ items for the sandbox, and each said, off, while it is under way.
    public static let stop = "Stop sandbox", delete = "Delete sandbox"
    public static let stopping = "Stopping sandbox", deleting = "Deleting sandbox"
    /// The delete's sheet: its title, what a delete does, and its button.
    public static let deleteTitle = "Delete this thread’s sandbox?"
    public static let deleteBody = "Everything on it goes, and this cannot be undone. Start sandbox makes the thread a new one from its channel’s template."
    /// While Sail looks at what it holds.
    public static let looking = "Looking at what it holds"
    /// What it found, or that it found nothing a delete would lose.
    public static let loses = "Deleting it loses this work:"
    public static let nothing = "Sail found nothing a delete would lose: no uncommitted, untracked, stashed or unpushed work in its repositories."
    /// A sandbox the owner's other threads share: one from before each thread had a sandbox of its own.
    public static let shared = "Your other threads that use this sandbox lose it too."
    /// What Sail cannot see, said under whatever it found.
    public static let notSeen = "Sail sees only git repositories in its home folder: files outside them, and files git ignores, go too."
    /// What the sheet offers where the look failed.
    public static let lookAgain = "Look again"
    /// A delete confirmed while Sail no longer asks the server: the connection's word ("Signed out", "Update Sail").
    public static func notDeleted(_ word: String) -> String {
        "The sandbox was not deleted: " + word.prefix(1).lowercased() + word.dropFirst()
    }

    /// A stop or a delete whose answer never came.
    public static let notKnownStopped = "Not known whether it stopped.", notKnownDeleted = "Not known whether it was deleted."

    /// Sail looked, but could not look inside the sandbox: why, in the server's words.
    public static func unread(_ why: String) -> String {
        "Sail could not look inside it (\(why)), so deleting it may lose work."
    }

    /// The look was refused or not answered: why.
    public static func lookFailed(_ why: String) -> String {
        "Sail could not look at what it holds. \(why)"
    }

    /// A repository its Environment names that is not in it.
    public static func missing(_ path: String) -> String {
        "\(path) is not in it."
    }

    /// How many of a kind of work a repository holds: "2 uncommitted changes", "1 untracked file", "1 stash", "3 unpushed commits".
    public static func counted(_ kind: SandboxLoss.Kind, _ count: Int) -> String {
        let (one, many) = switch kind {
        case .uncommitted: ("uncommitted change", "uncommitted changes")
        case .untracked: ("untracked file", "untracked files")
        case .stashes: ("stash", "stashes")
        case .unpushed: ("unpushed commit", "unpushed commits")
        }
        return "\(count) \(count == 1 ? one : many)"
    }

    /// The rest of a kind past those named.
    public static func more(_ count: Int) -> String {
        "and \(count) more"
    }
}

/// What deleting a thread's stopped sandbox loses, as its sheet says it, line by line, from the look Sail made at it
/// (``ComputerHoldings``): that the owner's other threads lose a shared sandbox too; then that Sail could not look inside it, and
/// why; or that it found nothing a delete would lose; or, repository by repository, each its path, then each kind of work it holds
/// (uncommitted changes, untracked files, stashes, unpushed commits) counted, its first names under it and the rest counted after
/// them, or that the repository is not in it; and, under whatever it found, what Sail cannot see.
public struct SandboxLoss: Equatable, Sendable {
    /// A kind of work a repository holds that no remote has.
    public enum Kind: CaseIterable, Equatable, Sendable {
        case uncommitted, untracked, stashes, unpushed
    }

    public enum Line: Equatable, Sendable {
        case shared
        case unread(String)
        case nothing
        case loses
        case repository(String)
        case missing(String)
        case kind(Kind, count: Int)
        case named(String)
        case more(Int)
        case notSeen

        /// Its words.
        public var said: String {
            switch self {
            case .shared: SandboxWords.shared
            case let .unread(why): SandboxWords.unread(why)
            case .nothing: SandboxWords.nothing
            case .loses: SandboxWords.loses
            case let .repository(path): path
            case let .missing(path): SandboxWords.missing(path)
            case let .kind(kind, count): SandboxWords.counted(kind, count)
            case let .named(name): name
            case let .more(count): SandboxWords.more(count)
            case .notSeen: SandboxWords.notSeen
            }
        }
    }

    public let lines: [Line]

    public init(_ holdings: ComputerHoldings) {
        var lines: [Line] = holdings.shared ? [.shared] : []
        if let unread = holdings.unread {
            lines.append(.unread(unread))
        } else if holdings.repositories.isEmpty {
            lines.append(.nothing)
        } else {
            lines.append(.loses)
            for repository in holdings.repositories {
                guard !repository.missing else {
                    lines.append(.missing(repository.path))
                    continue
                }
                lines.append(.repository(repository.path))
                let kinds: [(Kind, ComputerHoldings.Listed?)] = [
                    (.uncommitted, repository.uncommitted), (.untracked, repository.untracked), (.stashes, repository.stashes), (.unpushed, repository.unpushed),
                ]
                for case let (kind, listed?) in kinds {
                    lines.append(.kind(kind, count: listed.count))
                    lines += listed.shown.map(Line.named)
                    if listed.count > listed.shown.count { lines.append(.more(listed.count - listed.shown.count)) }
                }
            }
        }
        lines.append(.notSeen)
        self.lines = lines
    }
}
