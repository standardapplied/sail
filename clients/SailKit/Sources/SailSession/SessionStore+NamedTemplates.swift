import SailAPI

/// The company's named templates as the store holds them while a screen shows them (``SessionStore/showTemplates()``), by slug: read
/// as a list, and one alone by its slug. The server tells of a template made, changed, deleted or assigned
/// (`foundations.changed`), and of the progress of a build or an edit only to the channels assigned to it (`environment.changed`),
/// so one no channel of the person's uses is read again after each of their writes and as a screen asks
/// (``SessionStore/refreshTemplate(_:)``), never on a timer.
///
/// Each template is true at its own place: a cursor, and, among answers at one cursor (progress moves no cursor where no channel is
/// told), the order they were asked in. No answer older than what is held of a template is placed over it.
public struct HeldTemplates: Equatable, Sendable {
    /// Where a template is true.
    struct Mark: Equatable, Sendable {
        var at: Cursor
        var number: Int

        func admits(_ other: Mark) -> Bool {
            other.at > at || other.at == at && other.number >= number
        }
    }

    var items: [String: SandboxTemplate] = [:]
    /// Of each template held, or found gone.
    var marks: [String: Mark] = [:]
    var listed = false
    var failure: SailError?
    /// The slugs read and not found: deleted, or not the person's to read.
    public internal(set) var missing: Set<String> = []
    /// Why a template's own read failed, while nothing of it is held.
    public internal(set) var failed: [String: SailError] = [:]
    /// The company's people by id, to name who edits and saved a template.
    public internal(set) var names: [String: String] = [:]
    var holders: Set<Int> = []
    var reads = Floored()
    var single: [String: Floored] = [:]
    var people = Floored()
    /// The slugs whose change was refused as made over by another's and whose read again failed: the next change reads first.
    var unread: Set<String> = []
    /// Which holding of them it is: a read asked for one let go is never taken for the next's.
    var made = 0

    public init() {}

    /// The company's templates, the default first and then by slug; being read, or why they could not be.
    public var list: PageRead<[SandboxTemplate]> {
        guard listed else { return failure.map(PageRead.failed) ?? .reading }
        return .read(items.values.sorted { ($0.isDefault ? 0 : 1, $0.slug) < ($1.isDefault ? 0 : 1, $1.slug) })
    }

    public func template(_ slug: String) -> SandboxTemplate? {
        items[slug]
    }

    /// Whether a read of `slug` alone is waiting or on its way.
    public func reading(_ slug: String) -> Bool {
        single[slug]?.reading == true
    }

    /// Whether a screen holds them.
    var shown: Bool {
        !holders.isEmpty
    }

    private func admits(_ slug: String, _ mark: Mark) -> Bool {
        marks[slug].map { $0.admits(mark) } ?? true
    }

    /// `template` as answered at `mark`, unless what is held of it is newer.
    mutating func place(_ template: SandboxTemplate, _ mark: Mark) {
        guard admits(template.slug, mark) else { return }
        (items[template.slug], marks[template.slug]) = (template, mark)
        missing.remove(template.slug)
        failed[template.slug] = nil
        guard template.isDefault else { return }
        // One unmade is true as of this answer, so a read of it asked before does not make it the default again.
        for (slug, other) in items where slug != template.slug && other.isDefault && (marks[slug]?.at ?? mark.at) <= mark.at {
            items[slug]?.isDefault = false
            marks[slug] = mark
        }
    }

    /// `slug` deleted or not found as of `mark`, unless what is held of it is newer.
    mutating func remove(_ slug: String, _ mark: Mark) {
        guard admits(slug, mark) else { return }
        (items[slug], marks[slug]) = (nil, mark)
        failed[slug] = nil
        missing.insert(slug)
    }

    /// The whole list as read at `mark`: each template it holds placed, and each it does not removed, but where what is held of
    /// one is newer than the read.
    mutating func take(_ read: [SandboxTemplate], _ mark: Mark) {
        let slugs = Set(read.map(\.slug))
        for slug in items.keys where !slugs.contains(slug) { remove(slug, mark) }
        for template in read { place(template, mark) }
        (listed, failure) = (true, nil)
    }

    /// The server may count its cursors anew: what is held shows until it is read again, true at no place, and every read asked
    /// before is let go.
    mutating func forgetPlaces() {
        marks = [:]
        reads.letGo()
        people.letGo()
        for slug in single.keys { single[slug]?.letGo() }
    }
}

/// What the person asks of a named template.
public enum TemplateAct: Equatable, Sendable {
    case create(NewTemplate)
    case change(TemplateChange, tag: String)
    case makeDefault
    case delete
    case ask(TemplateAsk)
}

/// The person's last write of one named template, one a template at a time and none waiting on another's: under way; taken, what it
/// answered placed where the templates are held; refused in the server's words, which made nothing; not confirmed, when no answer
/// came, which may follow a write the server made (the template is read again, which says whether it did); or stale, its
/// repositories or size changed since they were read, with theirs. Kept until its screen lets it go. The store never sends one
/// again by itself.
public struct NamedTemplateWrite: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case underWay
        case taken
        case refused(SailError)
        case unconfirmed(SailError)
        case stale(theirs: SandboxTemplate)
    }

    /// Which screen asked it, and so says how it went.
    public enum Asker: Sendable {
        case list, page
    }

    public let slug: String
    public let act: TemplateAct
    public let asker: Asker
    public internal(set) var outcome = Outcome.underWay
    /// Its screen went while it was on its way: nobody is left to say how it went, unless that screen shows again before it lands.
    var left = false

    public var underWay: Bool {
        outcome == .underWay
    }
}

extension SessionStore {
    /// A screen shows the company's templates: they and the company's people are read, and the templates again while one shows as
    /// the stream says they changed, no closer than ``agentsFloor``; each screen holds them until it gives back the token this
    /// returns (``hideTemplates(_:)``). Nothing, and no token, unless the store ``asks``.
    @discardableResult
    public func showTemplates() -> Int? {
        guard asks else { return nil }
        templateTokens += 1
        let first = !namedTemplates.shown
        if first { namedTemplates.made = templateTokens }
        namedTemplates.holders.insert(templateTokens)
        if first || namedTemplates.failure != nil { readTemplatesAgain() }
        if first { readPeople() }
        return templateTokens
    }

    /// The screen given `token` is gone: once none shows them, what was held is let go, and an answer on its way is not held.
    public func hideTemplates(_ token: Int?) {
        guard let token, namedTemplates.holders.remove(token) != nil, !namedTemplates.shown else { return }
        namedTemplates = HeldTemplates()
        settlePulls()
    }

    /// The person asked (Try again) or the server may have changed them: the list is read again.
    public func readTemplatesAgain() {
        if namedTemplates.failure != nil {
            namedTemplates.failure = nil
            onChange(.templates)
        }
        readTemplateList()
    }

    /// Pull to refresh: the list is read again, and this returns once it is not being read, or the screen went.
    public func refreshTemplates() async {
        guard asks else { return }
        await pulled(until: { [self] in !namedTemplates.reads.reading }) { _ in readTemplatesAgain() }
    }

    /// Template `slug` read again by itself: after a write, as the stream says its channels' Environments moved, and as a screen
    /// asks, which for a template no channel uses is the only way its build or edit is seen to move.
    public func readTemplate(_ slug: String) {
        guard namedTemplates.shown else { return }
        if namedTemplates.failed.removeValue(forKey: slug) != nil { onChange(.templates) }
        var reads = namedTemplates.single[slug] ?? Floored()
        let wanted = reads.want()
        namedTemplates.single[slug] = reads
        guard let number = wanted else { return }
        let made = namedTemplates.made
        spawn { [self] in
            defer { settlePulls() }
            let wait = reads.wait(now: uptime(), floor: Self.agentsFloor)
            if wait > .zero { guard (try? await sleep(wait)) != nil else { return } }
            guard !Task.isCancelled, namedTemplates.made == made, namedTemplates.single[slug]?.send(number, now: uptime()) == true else { return }
            let sent = nextTemplateNumber()
            let answer: Result<(SandboxTemplate, Cursor), SailError>
            do throws(SailError) {
                answer = .success(try await answered(.namedTemplate(slug)))
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                answer = .failure(error)
            }
            guard namedTemplates.made == made, namedTemplates.single[slug]?.asked == number else { return }
            switch answer {
            case let .success((template, at)): namedTemplates.place(template, .init(at: at, number: sent))
            case let .failure(error):
                if error.isNotFound {
                    namedTemplates.remove(slug, .init(at: namedTemplates.marks[slug]?.at ?? cursor ?? Cursor(0), number: sent))
                } else if namedTemplates.items[slug] == nil {
                    namedTemplates.failed[slug] = error
                }
            }
            let again = namedTemplates.single[slug]?.landed(number).again == true
            onChange(.templates)
            if again { readTemplate(slug) }
        }
    }

    /// Pull to refresh on one template's page: it is read again, and this returns once it is not being read, or the screen went.
    public func refreshTemplate(_ slug: String) async {
        guard asks else { return }
        await pulled(until: { [self] in namedTemplates.single[slug]?.reading != true }) { _ in readTemplate(slug) }
    }

    // MARK: Writes

    /// Writes `act` of template `slug` (a new one's, for ``TemplateAct/create(_:)``). Nothing is sent while a write of that template
    /// is on its way, or unless the store ``asks``; whether it was sent. Writes of other templates go beside it.
    @discardableResult
    public func write(template slug: String, _ act: TemplateAct, asker: NamedTemplateWrite.Asker) -> Bool {
        guard asks, namedTemplateWrites[slug]?.underWay != true else { return false }
        namedTemplateWrites[slug] = NamedTemplateWrite(slug: slug, act: act, asker: asker)
        onChange(.templates)
        spawn { [self] in
            let era = generation
            let outcome: NamedTemplateWrite.Outcome
            do throws(SailError) {
                outcome = try await send(act, of: slug, era: era)
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                outcome = await self.outcome(of: error, act, slug: slug)
                guard !Task.isCancelled else { return }
            }
            finish(slug, act, outcome)
        }
        return true
    }

    /// Lets go of what is said of `slug`'s write: its screen has said it.
    public func letGo(templateWrite slug: String) {
        guard namedTemplateWrites[slug]?.underWay == false else { return }
        namedTemplateWrites[slug] = nil
        onChange(.templates)
    }

    /// The screen that asked `slug`'s write went: it is let go, once it lands where it is on its way.
    public func leave(templateWrite slug: String) {
        guard namedTemplateWrites[slug]?.underWay == true else { return letGo(templateWrite: slug) }
        namedTemplateWrites[slug]?.left = true
        // Another screen of the template may take it over.
        onChange(.templates)
    }

    /// The screen that left `slug`'s write on its way shows again: whether it was left, and is that screen's to say again.
    public func claim(templateWrite slug: String) -> Bool {
        guard namedTemplateWrites[slug]?.left == true else { return false }
        namedTemplateWrites[slug]?.left = false
        return true
    }

    /// Sends `act` and places what it answers, unless everything was read again since it was asked (`era`), where its cursor says
    /// nothing any more and the read again after the write says what stands.
    private func send(_ act: TemplateAct, of slug: String, era: Int) async throws(SailError) -> NamedTemplateWrite.Outcome {
        switch act {
        case .delete:
            let (_, at) = try await answered(.deleteTemplate(slug))
            if era == generation, namedTemplates.shown { namedTemplates.remove(slug, .init(at: at, number: nextTemplateNumber())) }
        case let .create(new):
            place(try await answered(try .createTemplate(new)), era: era)
        case let .change(change, tag):
            if change.changesDefinition, namedTemplates.unread.contains(slug) {
                // Nothing is sent until theirs is read: a read that fails refuses it, as nothing was asked.
                let theirs: (SandboxTemplate, Cursor)
                do throws(SailError) {
                    theirs = try await answered(.namedTemplate(slug))
                } catch {
                    _ = ends(error)
                    return .refused(error)
                }
                place(theirs, era: era)
                namedTemplates.unread.remove(slug)
                if theirs.0.tag != tag { return .stale(theirs: theirs.0) }
            }
            place(try await answered(try .changeTemplate(slug, change, tag: tag)), era: era)
        case .makeDefault:
            place(try await answered(try .makeDefaultTemplate(slug)), era: era)
        case let .ask(ask):
            place(try await answered(try .namedTemplate(ask, slug: slug)), era: era)
        }
        return .taken
    }

    private func place(_ answer: (SandboxTemplate, Cursor), era: Int) {
        guard era == generation, namedTemplates.shown else { return }
        namedTemplates.place(answer.0, .init(at: answer.1, number: nextTemplateNumber()))
    }

    /// A write that failed with `error`: stale, with theirs read again, when the server found the template changed since it was
    /// read and the read again answers; refused in its words when it took nothing; not confirmed otherwise.
    private func outcome(of error: SailError, _ act: TemplateAct, slug: String) async -> NamedTemplateWrite.Outcome {
        guard case .change = act, case let .refused(refusal) = error, refusal.code == .known(.preconditionFailed) else {
            return error.tookNothing ? .refused(error) : .unconfirmed(error)
        }
        let era = generation
        do throws(SailError) {
            let theirs = try await answered(.namedTemplate(slug))
            place(theirs, era: era)
            return .stale(theirs: theirs.0)
        } catch {
            _ = ends(error)
            namedTemplates.unread.insert(slug)
            return .refused(.refused(refusal))
        }
    }

    /// `slug`'s write is over: its outcome kept for its screen, and the template read again, as no event may say what stands now.
    private func finish(_ slug: String, _ act: TemplateAct, _ outcome: NamedTemplateWrite.Outcome) {
        guard namedTemplateWrites[slug]?.underWay == true else { return }
        if namedTemplateWrites[slug]?.left == true { namedTemplateWrites[slug] = nil } else { namedTemplateWrites[slug]?.outcome = outcome }
        onChange(.templates)
        switch (act, outcome) {
        case (.delete, .taken): readTemplateList()
        case (.makeDefault, .taken): readTemplateList()
        case (.create, .refused), (_, .stale): break
        default: readTemplate(slug)
        }
    }

    // MARK: Reading

    /// The stream came back after a break, in which any of it may have changed, and the server may count from anew.
    func readTemplatesAfterBreak() {
        guard namedTemplates.shown else { return }
        namedTemplates.forgetPlaces()
        readTemplateList()
        readPeople()
    }

    /// The stream told `change`, which touched `changed`: a template made, changed, deleted or assigned, or a channel joined or
    /// left, or the person's own role changed, reads the list again; an Environment that moved reads the templates its channel
    /// uses; a person who changed reads the names again.
    func templatesTold(_ change: Change, _ changed: Changed) {
        guard namedTemplates.shown else { return }
        switch change.type {
        case "environment.changed":
            guard let channel = change.channelID else { return }
            for slug in namedTemplates.items.values.filter({ $0.channels.contains(channel) }).map(\.slug).sorted() { readTemplate(slug) }
        case "channel.added", "channel.removed": readTemplateList()
        case "person.changed":
            if isMine(change) { readTemplateList() }
            readPeople()
        default:
            if changed.contains(.templates) { readTemplateList() }
        }
    }

    private func nextTemplateNumber() -> Int {
        templateNumber += 1
        return templateNumber
    }

    private func readTemplateList() {
        guard namedTemplates.shown, let number = namedTemplates.reads.want() else { return }
        let reads = namedTemplates.reads, made = namedTemplates.made
        spawn { [self] in
            defer { settlePulls() }
            let wait = reads.wait(now: uptime(), floor: Self.agentsFloor)
            if wait > .zero { guard (try? await sleep(wait)) != nil else { return } }
            guard !Task.isCancelled, namedTemplates.made == made, namedTemplates.reads.send(number, now: uptime()) else { return }
            let sent = nextTemplateNumber()
            let answer: Result<(SandboxTemplates, Cursor), SailError>
            do throws(SailError) {
                answer = .success(try await answered(.templates))
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                answer = .failure(error)
            }
            guard namedTemplates.made == made, namedTemplates.reads.asked == number else { return }
            switch answer {
            case let .success((read, at)): namedTemplates.take(read.templates, .init(at: at, number: sent))
            case let .failure(error): if !namedTemplates.listed { namedTemplates.failure = error }
            }
            let again = namedTemplates.reads.landed(number).again
            onChange(.templates)
            if again { readTemplateList() }
        }
    }

    /// The company's people, whose names alone are kept; a failure is unsaid, as a name not held is said as someone's.
    private func readPeople() {
        guard namedTemplates.shown, let number = namedTemplates.people.want() else { return }
        let reads = namedTemplates.people, made = namedTemplates.made
        spawn { [self] in
            let wait = reads.wait(now: uptime(), floor: Self.agentsFloor)
            if wait > .zero { guard (try? await sleep(wait)) != nil else { return } }
            guard !Task.isCancelled, namedTemplates.made == made, namedTemplates.people.send(number, now: uptime()) else { return }
            var people: People?
            do throws(SailError) {
                people = try await answered(.people).0
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
            }
            guard namedTemplates.made == made, namedTemplates.people.asked == number else { return }
            if let people { namedTemplates.names = Dictionary(people.people.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }) }
            let again = namedTemplates.people.landed(number).again
            onChange(.templates)
            if again { readPeople() }
        }
    }
}
