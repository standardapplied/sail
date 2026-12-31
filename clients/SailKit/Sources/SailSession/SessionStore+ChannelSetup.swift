import SailAPI

/// What a channel is set up with as the store holds it while a page shows it (``SessionStore/showChannelSetup(_:)``), with the
/// company's templates it may be given: read whole, and read again as the stream says any of it changed. It is true at a cursor: a
/// write's answer above it is placed in it and moves it there, and a read taken before that answer is not held but asked again.
public struct HeldChannelSetup: Equatable, Sendable {
    public internal(set) var setup = PageRead<ChannelSetup>.reading
    public internal(set) var templates = PageRead<[SandboxTemplate]>.reading
    var at: Cursor?
    /// The pages that hold it, by the token each was given.
    var holders: Set<Int>
    var reads = Floored()
    /// Which holding of it it is: a read asked for one let go is never taken for the next's.
    let made: Int

    init(made: Int) {
        holders = [made]
        self.made = made
    }

    /// A read at `cursor` in place of what is held: whether it was taken, or is older than what a write's answer placed.
    mutating func take(_ read: ChannelSetup, at cursor: Cursor) -> Bool {
        if let at, cursor < at { return false }
        (setup, at) = (.read(read), cursor)
        return true
    }

    /// What a write answered at `cursor` placed in what is held, unless a read as late as it already shows it.
    mutating func place(at cursor: Cursor, _ change: (inout ChannelSetup) -> Void) {
        guard var held = setup.value, at.map({ cursor > $0 }) ?? true else { return }
        change(&held)
        (setup, at) = (.read(held), cursor)
    }
}

/// The person's assignment of a template to a channel, one a channel at a time: on its way, or failed in the server's words until its
/// page lets it go. One that was taken is let go at once, placed where the channel's setup is held.
public struct TemplateAssign: Equatable, Sendable {
    public let template: String
    public internal(set) var failed: SailError?
    /// Its page went while it was on its way: nobody is left to say it failed, unless that page shows again before it lands.
    var left = false

    public var underWay: Bool {
        failed == nil
    }
}

extension SessionStore {
    /// A page shows what `channel` is set up with: it is read with the company's templates, and again while one shows as the stream
    /// says its Environment or the company's agents, skills, connectors or templates changed, no closer than ``agentsFloor``; each page
    /// holds it until it gives back the token this returns (``hideChannelSetup(_:token:)``). Nothing, and no token, unless the store ``asks``;
    /// a second page reads nothing twice.
    @discardableResult
    public func showChannelSetup(_ channel: String) -> Int? {
        guard asks else { return nil }
        channelSetupTokens += 1
        if channelSetups[channel] == nil {
            channelSetups[channel] = HeldChannelSetup(made: channelSetupTokens)
            onChange(.channelSetup)
            readChannelSetup(channel)
        } else {
            channelSetups[channel]?.holders.insert(channelSetupTokens)
            if channelSetups[channel]?.setup.failure != nil { readChannelSetupAgain(channel) }
        }
        return channelSetupTokens
    }

    /// The page given `token` is gone: once none shows `channel`'s setup, it is let go, and an answer on its way is not held.
    public func hideChannelSetup(_ channel: String, token: Int?) {
        guard let token, channelSetups[channel]?.holders.remove(token) != nil, channelSetups[channel]?.holders.isEmpty == true else { return }
        channelSetups[channel] = nil
        settlePulls()
    }

    /// The person asked (Try again): `channel`'s setup is read again where a page shows it, once more after a read on its way.
    public func readChannelSetupAgain(_ channel: String) {
        if channelSetups[channel]?.setup.failure != nil {
            channelSetups[channel]?.setup = .reading
            onChange(.channelSetup)
        }
        readChannelSetup(channel)
    }

    /// Pull to refresh, or a list of templates opened, which offers what the server has now: `channel`'s setup and the templates are
    /// read again, and this returns once none of them is being read, or the page went. The floor bounds how often a pull reads.
    public func refreshChannelSetup(_ channel: String) async {
        guard asks else { return }
        await pulled(until: { [self] in channelSetups[channel]?.reads.reading != true }) { _ in readChannelSetupAgain(channel) }
    }

    /// Assigns the template `slug` to `channel`. Nothing is sent while another assignment of the channel's is on its way, or unless
    /// the store ``asks``. Its answer is placed where the channel's setup and its Environment are held.
    public func assign(template slug: String, to channel: String) {
        guard asks, templateAssigns[channel]?.underWay != true else { return }
        templateAssigns[channel] = TemplateAssign(template: slug)
        onChange(.channelSetup)
        spawn { [self] in
            do throws(SailError) {
                let (assigned, at) = try await answered(try .assignTemplate(slug, channel: channel))
                templateAssigns[channel] = nil
                place(assigned.environment, at: at, answer: true)
                onChange(.environment)
                placeSetup(of: channel, at: at) { $0.take(assigned) }
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                if templateAssigns[channel]?.left == true { templateAssigns[channel] = nil } else { templateAssigns[channel]?.failed = error }
            }
            onChange(.channelSetup)
        }
    }

    /// Lets go of `channel`'s assignment that failed: its page has said it.
    public func letGo(templateAssign channel: String) {
        guard templateAssigns[channel]?.underWay == false else { return }
        templateAssigns[channel] = nil
        onChange(.channelSetup)
    }

    /// The page that asked `channel`'s assignment went: it is let go, once it lands where it is on its way.
    public func leave(templateAssign channel: String) {
        if templateAssigns[channel]?.underWay == true { templateAssigns[channel]?.left = true } else { letGo(templateAssign: channel) }
    }

    /// The page that left `channel`'s assignment on its way shows again: whether it was left, and is that page's to act on again.
    public func claim(templateAssign channel: String) -> Bool {
        guard templateAssigns[channel]?.left == true else { return false }
        templateAssigns[channel]?.left = false
        return true
    }

    /// What a write answered at `cursor` placed in `channel`'s setup, where it is held.
    func placeSetup(of channel: String, at cursor: Cursor, _ change: (inout ChannelSetup) -> Void) {
        guard channelSetups[channel] != nil else { return }
        channelSetups[channel]?.place(at: cursor, change)
        onChange(.channelSetup)
    }

    /// The stream came back after a break, in which any of it may have changed: every setup a page shows is read again, at whatever
    /// cursor the server is at now, a read asked before the break let go.
    func readChannelSetupsAgain() {
        for channel in channelSetups.keys.sorted() {
            channelSetups[channel]?.at = nil
            channelSetups[channel]?.reads.letGo()
            readChannelSetup(channel)
        }
    }

    /// The stream told `change`, which touched `changed`: a setup shown is read again where its own channel's Environment changed, or
    /// where an agent, a skill, a connector or a template did, which does not say whose; one that was gone, once its channel is the
    /// person's again; and every one where the person's own role changed, as what they may do is in it.
    func channelSetupsTold(_ change: Change, _ changed: Changed) {
        if change.type == "environment.changed" {
            if let channel = change.channelID { readChannelSetup(channel) }
        } else if change.type == "channel.added" {
            if let channel = change.channelID, channelSetups[channel]?.setup.failure?.isNotFound == true { readChannelSetupAgain(channel) }
        } else if !changed.isDisjoint(with: [.routines, .skills, .connectors, .templates]) || isMine(change) {
            for channel in channelSetups.keys.sorted() { readChannelSetup(channel) }
        }
    }

    /// Whether `change` tells of the person themselves among the company's people.
    private func isMine(_ change: Change) -> Bool {
        guard change.type == "person.changed", let told = try? change.object(PersonChange.self) else { return false }
        return told.person.id == me?.person.id
    }

    /// Channel `channel` is gone for the person: its setup says so, in the words the server refuses it in.
    func forgetSetup(of channel: String) {
        guard channelSetups[channel] != nil else { return }
        channelSetups[channel]?.reads.letGo()
        channelSetups[channel]?.setup = .failed(.channelGone)
        onChange(.channelSetup)
        settlePulls()
    }

    private func readChannelSetup(_ channel: String) {
        guard var held = channelSetups[channel] else { return }
        let wanted = held.reads.want()
        channelSetups[channel] = held
        guard let number = wanted else { return }
        let made = held.made
        spawn { [self] in
            defer { settlePulls() }
            let wait = held.reads.wait(now: uptime(), floor: Self.agentsFloor)
            if wait > .zero { guard (try? await sleep(wait)) != nil else { return } }
            guard !Task.isCancelled, channelSetups[channel]?.made == made, channelSetups[channel]?.reads.send(number, now: uptime()) == true else { return }
            guard let setup = await asked(.setup(channel: channel)), isReading(channel, made: made, number) else { return }
            let taken = hold(setup, in: channel)
            onChange(.channelSetup)
            guard let templates = await asked(.templates), isReading(channel, made: made, number) else { return }
            hold(templates, in: channel)
            let again = channelSetups[channel]?.reads.landed(number).again == true
            onChange(.channelSetup)
            if again || !taken { readChannelSetup(channel) }
        }
    }

    /// Whether read `number` of the holding `made` of `channel`'s setup is still the one asked last.
    private func isReading(_ channel: String, made: Int, _ number: Int) -> Bool {
        guard let held = channelSetups[channel] else { return false }
        return held.made == made && held.reads.asked == number
    }

    /// What `endpoint` answers, or why it could not be read; nil once the store ended.
    private func asked<Answer>(_ endpoint: Endpoint<Answer>) async -> Result<(Answer, Cursor), SailError>? {
        do throws(SailError) {
            return .success(try await answered(endpoint))
        } catch {
            return Task.isCancelled || ends(error) ? nil : .failure(error)
        }
    }

    /// A read of the setup held, unless a write's answer overtook it, which is false. A failure is said only where nothing is held,
    /// or where the server has the channel for the person no more.
    private func hold(_ read: Result<(ChannelSetup, Cursor), SailError>, in channel: String) -> Bool {
        switch read {
        case let .success((setup, at)): return channelSetups[channel]?.take(setup, at: at) ?? true
        case let .failure(error):
            if channelSetups[channel]?.setup.value == nil || error.isNotFound { channelSetups[channel]?.setup = .failed(error) }
            return true
        }
    }

    /// The company's templates, by the same rule: a failure is said only where none are held.
    private func hold(_ read: Result<(SandboxTemplates, Cursor), SailError>, in channel: String) {
        switch read {
        case let .success((templates, _)): channelSetups[channel]?.templates = .read(templates.templates)
        case let .failure(error): if channelSetups[channel]?.templates.value == nil { channelSetups[channel]?.templates = .failed(error) }
        }
    }
}

extension SailError {
    /// What a channel taken away says in place of a server's refusal.
    static let channelGone = SailError.refused(Refusal(code: .known(.notFound), message: "Channel not found."))
}
