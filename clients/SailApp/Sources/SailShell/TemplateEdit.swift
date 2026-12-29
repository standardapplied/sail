import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// A channel's template as the person builds and edits it from its Environment (``EnvironmentPane``), over the app's
/// ``SessionStore``: every verb is one ask of the store's (``SessionStore/ask(template:_:)``), offered only where the kit says the
/// server would take it (``ChannelEnvironment/templateOffers(me:)``) and the store still asks; what comes of it is the
/// Environment's events' to say, and a refusal is said in the server's words where the action was taken: on the card, under the
/// session's bar, or under the Save sheet's note.
///
/// **The edit session** (``TemplateSession``) stands in the page's place once the person asked for it: Edit or Take Over pressed
/// and the edit then theirs, or Continue Editing. It ends, the edit staying open at the server, when another channel or view is
/// shown; an open edit is no part of the window's place, so going back to the Environment shows its page, which offers Continue
/// Editing. Save asks for a note (the kit's rule as it is typed, ``TemplateNote``); Discard asks first. When the person's own save
/// or discard ends the edit, the page comes back and its card says so; when the edit ends any other way (taken over, saved or
/// discarded elsewhere, the person no longer an admin), the terminal ends and the session says what happened in its place.
///
/// **Its terminal** (``TemplateTerminal``) is asked only for a person's press. On an edit that runs, Edit, Continue Editing and Take
/// Over are that press; it is asked again, with no other, when a save or a discard that stopped the template leaves the edit open
/// and running. On a template that stopped (left alone two hours, or by a take-over), the session says so and only Start asks its
/// ticket, which starts it: no store change and no reconnect does (the terminal's ``TemplateWatch``, told every change of the
/// store). The terminal takes the keys only where the person asked for it.
@MainActor
package final class TemplateEdit: NSObject, NSTextFieldDelegate {
    typealias Editing = ChannelEnvironment.Template.Editing

    /// What the session says once the edit is no longer this person's.
    enum Gone: Equatable {
        case takenOver(Editing)
        case notAllowed
        case elsewhere(was: String?, now: String?)
    }

    package private(set) var session: TemplateSession?
    package private(set) var terminal: TemplateTerminal?
    package private(set) var saveSheet: Sheet?
    package private(set) var discardSheet: Sheet?
    package private(set) var takeOverSheet: Sheet?
    /// An ask from the card the server refused or did not answer, until the next one or the page is left.
    private(set) var refused: TemplateRefused?
    /// What became of the person's own save or discard, on the card until the next ask or the page is left.
    private(set) var ended: EnvironmentFacts.Notice?

    private unowned let pane: EnvironmentPane
    private let mono: LabelFont
    private let titleFont: TitleFont
    /// The person pressed Edit or took the edit over: the session stands once the edit is theirs to type in.
    private var entering = false
    /// The person asked for the terminal, and the template has not stopped since.
    private var wanted = false
    /// The stopped edit the person pressed Start on: its terminal's ticket starts it.
    private var started: Editing?
    /// The person's edit as the session last saw it: its phase, since when, and the template's version then.
    private var last: (phase: Open<EditPhase>, since: Date, version: String?)?
    /// The save or discard the person sent, until the server refuses it or tells a verb of theirs failed: an edit gone after it
    /// is taken as its doing, whether or not its answer and its `saving` or `discarding` were heard.
    private var sent: TemplateVerb?
    private var gone: Gone?
    /// A discard refused, or a save refused after its sheet went: said under the session's bar.
    private var underBar: TemplateRefused?
    /// The edit the Take Over sheet names.
    private var taking: Editing?

    init(pane: EnvironmentPane, mono: LabelFont, titleFont: TitleFont) {
        self.pane = pane
        self.mono = mono
        self.titleFont = titleFont
    }

    private var store: SessionStore? {
        pane.store
    }

    /// The Environment the store holds for the channel shown.
    private var environment: ChannelEnvironment? {
        guard let held = store?.environment, held.channel == pane.channel else { return nil }
        return held.environment
    }

    private var me: String? {
        store?.me?.person.id
    }

    /// What the kit says the server would take of the person now, whether or not the store asks.
    private var offers: TemplateOffers {
        guard let me, let environment else { return .none }
        return environment.templateOffers(me: me)
    }

    /// The edit, while it is this person's.
    private var mine: Editing? {
        guard let editing = environment?.template?.editing, editing.by == me else { return nil }
        return editing
    }

    /// What the person asked of this channel's template that is not answered yet.
    var asking: TemplateAsk? {
        guard let write = store?.templateWrite, write.channel == pane.channel, write.outcome == .underWay else { return nil }
        return write.ask
    }

    /// Whether what is held of the channel's Environment is the server's word as it stands: read, and kept by a stream live with
    /// no gap. What the terminal's reconnects wait for (``TemplateWatch``).
    var current: Bool {
        guard let store, let held = store.environment, held.channel == pane.channel else { return false }
        return held.isRead && store.liveWithoutGap
    }

    // MARK: What the person asks

    /// The Template section's action pressed. Nothing while the store does not ask, another ask is not answered, or the kit no
    /// longer offers it.
    func pressed(_ action: EnvironmentFacts.Action) {
        guard let store, store.asks, pane.channel != nil, asking == nil else { return }
        let offers = offers
        switch action {
        case .build where offers.build:
            clear()
            _ = send(.build)
        case .edit where offers.edit:
            clear()
            enter()
            entering = send(.edit)
        case .continueEditing where offers.continueEditing:
            clear()
            keepKeysForTerminal()
            stand()
            pane.show()
        case .takeOver where offers.takeOver: askTakeOver()
        default: break
        }
    }

    /// What the card said of an earlier ask, let go for the next.
    private func clear() {
        (refused, ended) = (nil, nil)
    }

    /// The person asked for the edit: the session stands once it is theirs, and the keys are kept for its terminal.
    private func enter() {
        entering = true
        keepKeysForTerminal()
    }

    /// The person pressed for the terminal: the keys go to no view, wherever they were held (a press on a button moves none, so
    /// the sidebar's list may still hold them), kept for the terminal, which takes them as it comes unless they were given
    /// elsewhere meanwhile (``TemplateTerminal/arrived()``), as a thread's Terminal keeps them.
    private func keepKeysForTerminal() {
        pane.window?.makeFirstResponder(nil)
    }

    /// The session stands in the page's place: keys held in the page, which it hides, go to no view.
    private func letGoOfPageKeys() {
        guard let window = pane.window, let holder = KeyHolder.of(window.firstResponder) as? NSView, holder.isDescendant(of: pane) else { return }
        window.makeFirstResponder(nil)
    }

    /// Take Over asks first, naming who edits it and since when, and takes it from exactly them.
    private func askTakeOver() {
        guard takeOverSheet == nil, let window = pane.window, let editing = environment?.template?.editing else { return }
        let sheet = Self.takeOver(from: pane.named(editing.by), since: clock(editing.since), look: pane.look, titleFont: titleFont)
        (takeOverSheet, taking) = (sheet, editing)
        sheet.ask(on: window) { [weak self] confirmed in
            guard let self else { return }
            (takeOverSheet, taking) = (nil, nil)
            guard confirmed, store?.asks == true, asking == nil else { return }
            clear()
            enter()
            entering = send(.takeOver(from: editing.by))
        }
    }

    private func askSave() {
        guard saveSheet == nil, let window = pane.window, store?.asks == true, offers.save, asking == nil else { return }
        underBar = nil
        let sheet = Self.save(keeping: environment?.template?.version, look: pane.look, mono: mono, titleFont: titleFont)
        sheet.field?.field.delegate = self
        saveSheet = sheet
        sheet.hold(on: window, confirmed: { [weak self] in self?.save() }, ended: { [weak self] in self?.saveSheet = nil })
        pane.show()
    }

    /// Save on the sheet: the note sent as typed, the sheet in flight until the server answers.
    private func save() {
        guard let sheet = saveSheet, let note = sheet.field?.field.stringValue, TemplateNote.problem(of: note) == nil, offers.save, send(.save(note: note)) else { return }
        Self.fly(sheet, TemplateWords.saving)
    }

    private func askDiscard() {
        guard discardSheet == nil, let window = pane.window, store?.asks == true, offers.discard, asking == nil, let mine else { return }
        underBar = nil
        let sheet = Self.discard(since: clock(mine.since), version: environment?.template?.version, look: pane.look, titleFont: titleFont)
        discardSheet = sheet
        sheet.hold(on: window, confirmed: { [weak self] in
            guard let self, let sheet = discardSheet, offers.discard, send(.discard) else { return }
            Self.fly(sheet, TemplateWords.discarding)
        }, ended: { [weak self] in self?.discardSheet = nil })
        pane.show()
    }

    /// `ask` sent for the channel shown: whether the store took it to send, which it does not while another ask of any channel's
    /// is not answered. A save or a discard sent is remembered (``sent``).
    private func send(_ ask: TemplateAsk) -> Bool {
        guard let store, let channel = pane.channel, asking == nil else { return false }
        store.ask(template: channel, ask)
        guard asking == ask else { return false }
        switch ask {
        case .save: sent = .save
        case .discard: sent = .discard
        case .build, .edit, .takeOver: break
        }
        return true
    }

    /// The note typed: what it breaks of the server's rule is said under it, and Save is on once it keeps it.
    package func controlTextDidChange(_: Notification) {
        saveSheet.map(Self.noted)
    }

    /// Return in the note saves, as Save does; Escape cancels, as Cancel does, while each is on.
    package func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): save()
        case #selector(NSResponder.cancelOperation(_:)): if saveSheet?.cancel.isEnabled == true { saveSheet?.withdraw() }
        default: return false
        }
        return true
    }

    /// Start, on a template that stopped: the person's press for its terminal, whose ticket starts it.
    private func start() {
        guard let mine, mine.phase == .known(.stopped), store?.asks == true, offers.terminal else { return }
        (started, wanted) = (mine, true)
        openTerminal()
        terminal?.pressed()
        terminal?.focus()
        pane.show()
    }

    // MARK: The sheets

    /// Save Template: one note, its rule under it, Save off until the note keeps the rule (``noted(_:)``).
    package static func save(keeping version: String?, look: Look, mono: LabelFont, titleFont: TitleFont) -> Sheet {
        let field = SailTextField(label: TemplateWords.note, placeholder: TemplateWords.notePlaceholder, help: TemplateWords.noteRule, look: look, mono: mono)
        let sheet = Sheet(title: TemplateWords.saveTitle, body: TemplateWords.saves(keeping: version), field: field, confirm: TemplateWords.save, kind: .primary, look: look, titleFont: titleFont)
        sheet.confirm.isEnabled = false
        return sheet
    }

    /// Save Template's note as it stands typed: what it breaks of the server's rule said under it (``TemplateNote``), the rule
    /// while it breaks nothing said, and Save on once it keeps it.
    package static func noted(_ sheet: Sheet) {
        let problem = TemplateNote.problem(of: sheet.field?.field.stringValue ?? "")
        sheet.say(error: TemplateWords.said(problem), remedy: nil, help: TemplateWords.noteRule)
        sheet.confirm.isEnabled = problem == nil
        sheet.refit()
    }

    /// The server's refusal of a save, in its words under the note.
    package static func refuse(_ sheet: Sheet, _ refused: TemplateRefused) {
        sheet.say(error: refused.words[0], remedy: refused.words.dropFirst().first, help: nil)
        sheet.refit()
    }

    /// Discard asks first, saying what is lost; Cancel takes Return.
    package static func discard(since clock: String, version: String?, look: Look, titleFont: TitleFont) -> Sheet {
        Sheet(
            title: TemplateWords.discardTitle, body: TemplateWords.discards(since: clock, version: version), confirm: TemplateWords.discardChanges, kind: .destructivePrimary, look: look,
            titleFont: titleFont
        )
    }

    /// Take Over asks first, naming who edits the template and since when.
    package static func takeOver(from name: String, since clock: String, look: Look, titleFont: TitleFont) -> Sheet {
        Sheet(title: TemplateWords.takeOverTitle, body: TemplateWords.takesOver(name, since: clock), confirm: TemplateWords.takeOver, kind: .primary, look: look, titleFont: titleFont)
    }

    /// `sheet` in flight, saying `word` on its confirm with nothing else acting; or, with none, as it was.
    package static func fly(_ sheet: Sheet, _ word: String?) {
        sheet.confirm.fly(word)
        sheet.cancel.isEnabled = word == nil
        sheet.field?.isEnabled = word == nil
    }

    // MARK: What the store tells

    /// The store changed: an ask answered is said where it was asked and let go; the session stands once an edit the person asked
    /// for is theirs; and the session is drawn as the Environment says the edit now.
    func told() {
        took()
        terminal?.tell(environment, me: me)
        if asking == nil {
            for sheet in [saveSheet, discardSheet].compactMap(\.self) where sheet.confirm.busyWord != nil {
                Self.fly(sheet, nil)
            }
        }
        if store?.asks != true {
            for sheet in [saveSheet, discardSheet, takeOverSheet] {
                sheet?.withdraw()
            }
            entering = false
        }
        guard let environment, let me else {
            session?.show(shows(nil))
            return
        }
        let editing = environment.template?.editing
        if takeOverSheet != nil, editing != taking { takeOverSheet?.withdraw() }
        if entering {
            let onItsWay = editing?.by == me && (editing?.phase == .known(.opening) || editing?.phase == .known(.takingOver))
            if editing?.by == me, editing?.rests == true, offers.continueEditing {
                stand()
            } else if !onItsWay, asking == nil {
                entering = false
            }
        }
        guard session != nil else { return }
        follow(environment, me: me)
        session?.show(shows(environment.template))
    }

    /// The answer to an ask of the person's, let go by the store, then said where it was asked: a save or a discard taken ends its
    /// sheet, the Environment's events saying the rest; a save refused stands under its note, the sheet kept; a discard refused,
    /// under the session's bar; any other, on the card. One the server refused began nothing; one it did not answer may have.
    private func took() {
        guard let store, let write = store.templateWrite, write.outcome != .underWay else { return }
        store.settleTemplateWrite()
        guard write.channel == pane.channel else { return }
        switch (write.ask, write.outcome) {
        case (.save, .taken): saveSheet?.withdraw()
        case (.discard, .taken): discardSheet?.withdraw()
        case let (ask, .refused(error)), let (ask, .unconfirmed(error)):
            let said = TemplateRefused(ask, error)
            if case .refused = write.outcome { sent = nil }
            switch ask {
            case .save:
                guard let saveSheet else { return underBar = said }
                Self.fly(saveSheet, nil)
                Self.refuse(saveSheet, said)
                if let field = saveSheet.field?.field { saveSheet.window.makeFirstResponder(field) }
            case .discard:
                underBar = said
                discardSheet?.withdraw()
            case .build, .edit, .takeOver:
                entering = false
                refused = said
            }
        case (_, .taken), (_, .underWay): break
        }
    }

    /// The session as `environment` leaves it: its terminal asked, ended or left, and the session ended where the edit is no
    /// longer this person's. A template not read concludes nothing: its terminal is let go until it is read. An edit gone is the
    /// person's own save where the server was last heard saving it, or they sent one and the version moved; their own discard
    /// where it was heard discarding, or they sent one and the version stands; else someone's doing elsewhere.
    private func follow(_ environment: ChannelEnvironment, me: String) {
        guard let template = environment.template else { return endTerminal() }
        if case .takenOver = gone, let editing = template.editing, editing.by == me, editing.rests { gone = nil }
        guard gone == nil else { return }
        guard let editing = template.editing, editing.by == me else {
            let was = last
            endTerminal()
            wanted = false
            saveSheet?.withdraw()
            discardSheet?.withdraw()
            if let editing = template.editing {
                gone = .takenOver(editing)
            } else if was?.phase == .known(.saving) || sent == .save && template.version != was?.version {
                finish(saying: .init(.info, TemplateWords.savedAs(template.version), line: template.version.map(EnvironmentWords.newThreadsStart)))
            } else if was?.phase == .known(.discarding) || sent == .discard && template.version == was?.version {
                finish(saying: .init(.info, TemplateWords.discarded, line: TemplateWords.staysAt(template.version)))
            } else {
                gone = .elsewhere(was: was?.version, now: template.version)
            }
            return
        }
        last = (editing.phase, editing.since, template.version)
        if editing.rests, asking == nil, template.failed?.by == me { sent = nil }
        switch editing.phase {
        case .known(.open) where offers.continueEditing:
            started = nil
            if wanted, terminal == nil { openTerminal() }
        case .known(.stopped) where offers.continueEditing:
            guard editing != started else { break }
            (started, wanted) = (nil, false)
            endTerminal()
        case .known(.open), .known(.stopped):
            endTerminal()
            guard environment.may?.template != true else { break }
            saveSheet?.withdraw()
            discardSheet?.withdraw()
            gone = .notAllowed
        case .known(.opening), .known(.saving), .known(.discarding), .known(.takingOver), .unknown:
            started = nil
            endTerminal()
        }
    }

    /// What the session shows of the person's edit in `template`, or what it says of an edit no longer theirs.
    private func shows(_ template: ChannelEnvironment.Template?) -> TemplateSessionShows {
        let since = last.map { clock($0.since) } ?? ""
        if let gone {
            let said: TemplateSessionShows.Said = switch gone {
            case let .takenOver(editing):
                .init(TemplateWords.tookOver(pane.named(editing.by)), body: TemplateWords.theirsNow(pane.named(editing.by), since: clock(editing.since)), action: TemplateWords.showEnvironment)
            case .notAllowed: .init(TemplateWords.noLongerYours, body: TemplateWords.onlyAdmins, action: TemplateWords.showEnvironment)
            case let .elsewhere(was, now): .init(TemplateWords.endedElsewhere, body: TemplateWords.ended(was: was, now: now), action: TemplateWords.showEnvironment)
            }
            return TemplateSessionShows(since: "", save: .off, discard: .off, said: said)
        }
        guard let editing = mine else { return TemplateSessionShows(since: TemplateWords.since(since), save: .off, discard: .off) }
        let acts: TemplateSessionShows.Button = store?.asks == true && offers.save && asking == nil ? .on : .off
        var shows = TemplateSessionShows(since: TemplateWords.since(since, stopped: editing.phase == .known(.stopped)), save: acts, discard: acts)
        let failure = template?.failed.flatMap { $0.by == me ? EnvironmentFacts.Template.notice(of: $0, editing: editing, saying: pane.saying(me: me)) : nil }
        shows.notice = underBar.map { .init(.error, $0.words[0], line: $0.words.dropFirst().first) } ?? failure
        switch editing.phase {
        case .known(.stopped) where editing != started:
            let left = editing.leftAt != nil
            shows.notice = shows.notice ?? .init(.info, left ? TemplateWords.stoppedLeftAlone : TemplateWords.stopped, line: left ? TemplateWords.startToGoOn : TemplateWords.startKept)
            shows.starts = store?.asks == true && offers.terminal
        case .known(.open) where terminal == nil && offers.terminal:
            shows.said = .init(TemplateWords.running, action: store?.asks == true ? TemplateWords.openTerminal : nil)
        case .known(.saving): (shows.save, shows.discard, shows.said) = (.flying, .off, .init(TemplateWords.savingYours, body: TemplateWords.terminalEndsWith))
        case .known(.discarding): (shows.save, shows.discard, shows.said) = (.off, .flying, .init(TemplateWords.discardingYours))
        case .known(.opening), .known(.takingOver): (shows.save, shows.discard, shows.said) = (.off, .off, .init(TemplateWords.openingTitle, starting: true))
        case .known(.open), .known(.stopped), .unknown: break
        }
        if case .save = asking { (shows.save, shows.discard) = (.flying, .off) }
        if asking == .discard { (shows.save, shows.discard) = (.off, .flying) }
        return shows
    }

    private func clock(_ date: Date) -> String {
        TemplateBuild.clock(date, pane.timeZone)
    }

    // MARK: The session and its terminal

    /// The session standing in the page's place, for the edit as it is the person's now; its terminal wanted where the edit runs.
    private func stand() {
        entering = false
        guard session == nil, let mine else { return }
        let made = TemplateSession(look: pane.look, titleFont: titleFont)
        made.userInterfaceLayoutDirection = pane.userInterfaceLayoutDirection
        made.onSave = { [weak self] in self?.askSave() }
        made.onDiscard = { [weak self] in self?.askDiscard() }
        made.onStart = { [weak self] in self?.start() }
        made.onAction = { [weak self] in self?.acted() }
        (last, gone, underBar, started, sent) = (nil, nil, nil, nil, nil)
        wanted = mine.phase == .known(.open)
        letGoOfPageKeys()
        session = made
        pane.addSubview(made)
        pane.needsLayout = true
    }

    /// The action under the words in the terminal's place: Show Environment once the edit is no longer the person's, which brings
    /// the page back; else Open Terminal on an edit that runs with none here, the person's press for it.
    private func acted() {
        if gone == nil, let mine, mine.phase == .known(.open), offers.terminal, store?.asks == true {
            wanted = true
            openTerminal()
            terminal?.focus()
        } else {
            close()
        }
        pane.show()
    }

    private func openTerminal() {
        guard terminal == nil, let session, let channel = pane.channel, let machine = pane.machine else { return }
        let made = TemplateTerminal(channel: channel, machine: machine, current: { [weak self] in self?.current ?? false }, look: pane.look, mono: mono, titleFont: titleFont)
        made.tell(environment, me: me)
        made.onPress = { [weak self] in
            guard let self, let mine, mine.phase == .known(.stopped) else { return }
            started = mine
        }
        terminal = made
        session.terminal = made
        made.start()
    }

    /// The terminal let go, its session left to the host; keys held in it go to no view.
    private func endTerminal() {
        guard let terminal else { return }
        if let window = terminal.window, (KeyHolder.of(window.firstResponder) as? NSView)?.isDescendant(of: terminal) == true { window.makeFirstResponder(nil) }
        terminal.end()
        session?.terminal = nil
        self.terminal = nil
    }

    /// The session let go, the page back in its place; the edit stays as the server holds it.
    private func close() {
        endTerminal()
        saveSheet?.withdraw()
        discardSheet?.withdraw()
        if let session, let window = session.window, (KeyHolder.of(window.firstResponder) as? NSView)?.isDescendant(of: session) == true { window.makeFirstResponder(nil) }
        session?.removeFromSuperview()
        session = nil
        (last, gone, underBar, started, sent, wanted) = (nil, nil, nil, nil, nil, false)
    }

    /// The person's own save or discard ended the edit: the page is back, and its card says `notice`.
    private func finish(saying notice: EnvironmentFacts.Notice) {
        close()
        ended = notice
    }

    /// Another channel or view is shown, or another store holds the person: the session ends, and nothing more is said of what was
    /// asked here.
    func leave() {
        close()
        takeOverSheet?.withdraw()
        (entering, refused, ended) = (false, nil, nil)
    }

    func relook() {
        session?.look = pane.look
        terminal?.look = pane.look
        for sheet in [saveSheet, discardSheet, takeOverSheet] {
            sheet?.look = pane.look
        }
    }

    /// The Mac woke or reaches its network again: the terminal's session waiting to try again tries now.
    func reached() {
        terminal?.reached()
    }

    func signedInAgain() {
        terminal?.signedInAgain()
    }
}
