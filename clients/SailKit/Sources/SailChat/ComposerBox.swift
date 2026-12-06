import Foundation
import SailAPI

/// What a chat's composer shows now, whichever app draws it: what it offers, what its words do,
/// the messages waiting above it, the one quiet line it says, and the words that stand in its
/// place once the chat has ended or is gone.
public struct ComposerBox: Equatable, Sendable {
    /// The notices as one quiet line each, in the error ink while one says a refusal; `tip` says
    /// the rest: an unsent message's whole words, why a read failed.
    public struct Line: Equatable, Sendable {
        public let words: String
        public let tone: ChatWords.Tone
        public let tip: String?
    }

    public let offers: Composer
    public let placeholder: String
    /// A card waits: Send is not the one thing to do.
    public let answering: Bool
    /// The messages sent while a turn was open, oldest first: those logged and those still going.
    public let queued: [String]
    public let line: Line?
    public let ended: String?
    /// The box holds files to send: Send sends them with no words too.
    public let attached: Bool
    /// Why Send waits, said on the button's line while it does.
    public let waits: String?

    /// One row of a control's list in the box: what a person reads it as, the harness's own name
    /// for it where that differs, and what the harness says of it.
    public struct Choice: Equatable, Sendable {
        public let label: String
        public let detail: String?
        public let about: String?
        /// Whether it is the one in force; nil for a row that is no choice.
        public let current: Bool?
    }

    public init(
        offers: Composer, placeholder: String, answering: Bool, queued: [String], line: Line? = nil, ended: String? = nil, attached: Bool = false,
        waits: String? = nil
    ) {
        self.attached = attached
        self.waits = waits
        self.offers = offers
        self.placeholder = placeholder
        self.answering = answering
        self.queued = queued
        self.line = line
        self.ended = ended
    }

    /// What Send does with `draft`: nothing while the composer offers none, or the words are blank
    /// and no file is held.
    public func verb(for draft: String) -> Composer.Verb? {
        attached || Self.hasWords(draft) ? offers.verb : nil
    }

    /// Whether `draft` holds words to send: blank words go nowhere.
    public static func hasWords(_ draft: String) -> Bool {
        !draft.allSatisfy(\.isWhitespace)
    }

    /// Whether Send is the one primary for `draft`: it has words to send and no card waits for
    /// the person, whose answer is then the action to take.
    public func primary(for draft: String) -> Bool {
        Self.primary(sends: verb(for: draft) != nil, answering: answering)
    }

    public static func primary(sends: Bool, answering: Bool) -> Bool {
        sends && !answering
    }

    /// Whether Return sends: from a keyboard with keys of its own, without Shift, which makes a
    /// new line, and never while an input method is composing, whose Return takes its candidate.
    /// On a keyboard drawn on the screen Return is a new line and Send is the button.
    public static func returnSends(hardware: Bool, shift: Bool, composing: Bool) -> Bool {
        hardware && !shift && !composing
    }
}

/// The composer's mode control: the mode in force in the person's words, the chat's own modes each
/// with the harness's name for it and what it does, the one in force marked. It changes only
/// between turns and says why when it cannot; where the modes could not be read it says so and
/// offers Try Again alone.
public struct ModeControl: Equatable, Sendable {
    public enum Pick: Equatable, Sendable {
        case mode(String)
        case retry
    }

    public let modes: [AgentMode]
    public let mode: String
    public let changes: Bool
    public let unread: Bool

    public init(_ modes: [AgentMode], mode: String, changes: Bool, unread: Bool) {
        self.modes = modes
        self.mode = mode
        self.changes = changes
        self.unread = unread
    }

    public var title: String {
        unread ? ChatWords.modesUnread : modes.first { $0.mode == mode }?.label ?? mode
    }

    /// Whether it shows: the chat has modes, or they could not be read.
    public var shows: Bool {
        !modes.isEmpty || unread
    }

    public var enabled: Bool {
        changes || unread
    }

    /// Why it takes no press, while it takes none.
    public var why: String? {
        enabled ? nil : ChatWords.modeWaits
    }

    public var rows: [ComposerBox.Choice] {
        guard !unread else { return [ComposerBox.Choice(label: ChatWords.tryAgain, detail: nil, about: nil, current: nil)] }
        return modes.map { ComposerBox.Choice(label: $0.label, detail: $0.mode, about: $0.about.isEmpty ? nil : $0.about, current: $0.mode == mode) }
    }

    /// What choosing the row at `index` of ``rows`` asks for.
    public func pick(_ index: Int) -> Pick? {
        guard !unread else { return .retry }
        return modes.indices.contains(index) ? .mode(modes[index].mode) : nil
    }
}

/// The composer's model control: the model in force by its harness's own name for it, and the
/// models the harness listed for the person's sign-in, each with what the harness says of it, the
/// one in force marked. It shows only where the harness listed any, and changes only between
/// turns, saying why when it cannot.
public struct ModelControl: Equatable, Sendable {
    public let models: [ChatItem.Model]
    public let model: String?
    public let changes: Bool

    public init(_ models: [ChatItem.Model], model: String?, changes: Bool) {
        self.models = models
        self.model = model
        self.changes = changes
    }

    /// The one in force: the one so named, else the first that stands for the model a turn said
    /// it ran on, which is how the harness names a model nobody chose.
    private var current: Int? {
        guard let model else { return nil }
        return models.firstIndex { $0.name == model } ?? models.firstIndex { $0.resolved == model }
    }

    public var title: String {
        current.map { Self.line(models[$0].label ?? models[$0].name) } ?? ChatWords.model
    }

    public var shows: Bool {
        !models.isEmpty
    }

    /// Why it takes no press, while it takes none.
    public var why: String? {
        changes ? nil : ChatWords.modeWaits
    }

    public var rows: [ComposerBox.Choice] {
        let current = current
        return models.enumerated().map { index, model in
            ComposerBox.Choice(label: Self.line(model.label ?? model.name), detail: nil, about: model.about.map(Self.line).flatMap { $0.isEmpty ? nil : $0 }, current: index == current)
        }
    }

    /// The name of the model the row at `index` of ``rows`` asks for.
    public func pick(_ index: Int) -> String? {
        models.indices.contains(index) ? models[index].name : nil
    }

    /// `words` on one line, reading one way: a harness's words for a model come from its
    /// workspace, and may hold a line's end or a mark that turns the text around.
    static func line(_ words: String) -> String {
        let marks: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        return String(String.UnicodeScalarView(words.unicodeScalars.map { marks.contains($0.properties.generalCategory) ? " " : $0 }))
    }
}

extension ChatConversation {
    public var box: ComposerBox {
        let ended = model.gone.map(\.message) ?? (model.ended ? ChatWords.ended : nil)
        let queued = model.queued.map { ChatWords.said($0.text, attachments: $0.attachments) } + model.sending.filter(\.queued).map { ChatWords.said($0.text, attachments: $0.attachments) }
        return ComposerBox(
            offers: composer, placeholder: placeholder, answering: !model.held.isEmpty, queued: queued, line: line, ended: ended,
            attached: attachments?.chips.isEmpty == false, waits: waitingForUploads ? ChatWords.waitingForUploads : nil
        )
    }

    private var line: ComposerBox.Line? {
        let notices = notices, tips = notices.compactMap(\.tip)
        guard let first = notices.first else { return nil }
        let tone = notices.contains { $0.tone == .error } ? ChatWords.Tone.error : first.tone
        return ComposerBox.Line(words: notices.map(\.words).joined(separator: "\n"), tone: tone, tip: tips.isEmpty ? nil : tips.joined(separator: "\n"))
    }

    public var modeControl: ModeControl {
        ModeControl(modes, mode: mode, changes: composer.changes, unread: modesUnread)
    }

    public var modelControl: ModelControl {
        ModelControl(models, model: modelInForce, changes: composer.changes)
    }

    /// What `pick` asks of the chat: its mode set, or its modes read again.
    public func take(_ pick: ModeControl.Pick) async {
        switch pick {
        case let .mode(mode): await setMode(mode)
        case .retry: await readModes()
        }
    }

    /// The words a denial carries from the composer: none while it is blank.
    public static func denial(_ typed: String) -> String? {
        ComposerBox.hasWords(typed) ? typed : nil
    }

    /// Denies request `id` saying `words`, which left the composer: they come back, for a field
    /// still empty, when the denial was not taken.
    public func deny(_ id: String, saying words: String?) async -> String? {
        left(await answer(id, with: .deny(words)) ? nil : words)
    }
}
