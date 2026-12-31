import SailAPI

/// Which skill a write or a read of versions is about: its scope (the company's or the person's own) and its id, nil for one being made.
public struct SkillKey: Hashable, Sendable {
    public let scope: SkillScope
    public let id: String?

    public init(_ scope: SkillScope, id: String?) {
        self.scope = scope
        self.id = id
    }
}

/// A write of a skill the person asked for (WIRE.md 4zzd AE4): one a skill at a time, kept until the server answers it; then done,
/// with the skill it answered (none for a delete or a detach), for the page that asked to act on, or failed, in the server's words,
/// until the person asks another or the page lets it go. The store never sends one again by itself. One refused because someone else
/// wrote the skill since (`409`, WIRE.md 4zze AH5) has the skills read again.
public struct SkillWrite: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case create(SkillMade)
        case change(SkillChange)
        /// Version `n` written back as the newest, over the skill as the person was shown it.
        case rollBack(Int, over: SkillBasis?)
        case delete
        /// A company skill attached to a channel, or taken off it.
        case attach(channel: String)
        case detach(channel: String)
    }

    public enum Outcome: Equatable, Sendable {
        case underWay
        case done(Skill?)
        /// An attach found the skill attached to the channel already: nothing was sent, so nothing is to undo.
        case already
        case failed(SailError)
    }

    /// Who asked it, who alone acts on its outcome and lets it go: the skill's own page, or the Setup of the channel it is about.
    public enum Asker: Equatable, Sendable {
        case page, setup
    }

    public let key: SkillKey
    public let kind: Kind
    public let asker: Asker
    public internal(set) var outcome = Outcome.underWay
    /// Its page went while it was on its way: nobody is left to act on its outcome, unless that page shows again before it lands.
    var left = false

    /// Whether it is on its way.
    public var underWay: Bool {
        outcome == .underWay
    }
}

/// A skill's versions as its history holds them: the newest read, and which read is the last asked, so an answer of an earlier one
/// that lands after it is not kept.
public struct SkillVersionsRead: Equatable, Sendable {
    public internal(set) var read: PageRead<[SkillVersion]>
    var asked = 0
}

extension SessionStore {
    /// Asks the server for `kind` of skill `key`, for `asker`. Nothing is sent while another write of that skill is on its way, unless
    /// the store ``asks``, or where the write needs a skill made and `key` names none.
    public func write(_ kind: SkillWrite.Kind, skill key: SkillKey, asker: SkillWrite.Asker = .page) {
        guard asks, skillWrites[key]?.underWay != true else { return }
        if case .create = kind { guard key.id == nil else { return } } else { guard key.id != nil else { return } }
        send(SkillWrite(key: key, kind: kind, asker: asker))
    }

    /// Lets go of the write of skill `key` that is done or failed: the page that asked has acted on it.
    public func letGo(skillWrite key: SkillKey) {
        guard let write = skillWrites[key], !write.underWay else { return }
        skillWrites[key] = nil
        onChange(.skills)
    }

    /// The page that asked the write of skill `key` went: the write is let go, once it lands where it is on its way.
    public func leave(skillWrite key: SkillKey) {
        if skillWrites[key]?.underWay == true { skillWrites[key]?.left = true } else { letGo(skillWrite: key) }
    }

    /// The page that left the write of skill `key` on its way shows again: whether it was left, and is that page's to act on again.
    public func claim(skillWrite key: SkillKey) -> Bool {
        guard skillWrites[key]?.left == true else { return false }
        skillWrites[key]?.left = false
        return true
    }

    /// Reads skill `key`'s versions, newest first, held for its history (``skillVersions``): what was read kept meanwhile, and only
    /// the answer of the last read asked kept. One that fails is said only where nothing was read.
    public func readSkillVersions(_ key: SkillKey) {
        guard asks, let id = key.id else { return }
        var held = skillVersions[key] ?? SkillVersionsRead(read: .reading)
        held.asked += 1
        if held.read.value == nil { held.read = .reading }
        let number = held.asked
        skillVersions[key] = held
        onChange(.skills)
        spawn { [self] in
            let read: PageRead<[SkillVersion]>
            do throws(SailError) {
                read = .read(try await answered(.skillVersions(id, in: key.scope)).0.versions)
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                read = .failed(error)
            }
            guard var now = skillVersions[key], now.asked == number else { return }
            if read.failure == nil || now.read.value == nil { now.read = read }
            skillVersions[key] = now
            onChange(.skills)
        }
    }

    /// The skill of `key` as the store holds it, among the company's or the person's own.
    public func skill(_ key: SkillKey) -> Skill? {
        guard let id = key.id else { return nil }
        return heldSkills(key.scope)?.first { $0.id == id }
    }

    private func heldSkills(_ scope: SkillScope) -> [Skill]? {
        switch scope {
        case .company: foundations.skills?.value
        case .personal: foundations.personalSkills?.value
        }
    }

    private func send(_ write: SkillWrite) {
        let key = write.key
        skillWrites[key] = write
        onChange(.skills)
        spawn { [self] in
            let outcome: SkillWrite.Outcome
            do throws(SailError) {
                outcome = try await attachedAlready(write) ? .already : .done(try await answer(write))
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                outcome = .failed(error)
                if error.moved != nil { readAgain(skill: key) }
            }
            if skillWrites[key]?.left == true { skillWrites[key] = nil } else { skillWrites[key]?.outcome = outcome }
            onChange(.skills)
        }
    }

    /// Someone else wrote skill `key` since it was read: the skills a page shows are read again, and its versions where held.
    private func readAgain(skill key: SkillKey) {
        foundationsChanged(.skills)
        if skillVersions[key] != nil { readSkillVersions(key) }
    }

    /// Whether `write` attaches a skill the channel holds already, read first: the server answers an attach of one attached as if it
    /// made it, so an Undo of it would take away an attachment someone else made.
    private func attachedAlready(_ write: SkillWrite) async throws(SailError) -> Bool {
        guard case let .attach(channel) = write.kind, let id = write.key.id else { return false }
        let already = try await answered(.channelSkills(channel)).0.skills.contains { $0.id == id }
        if already { readChannelSetupAgain(channel) }
        return already
    }

    /// Sends `write` and holds what it answered: a skill placed among those held, one deleted taken out of them.
    private func answer(_ write: SkillWrite) async throws(SailError) -> Skill? {
        let scope = write.key.scope
        let id = write.key.id ?? ""
        switch write.kind {
        case let .create(made): return hold(try await answered(.createSkill(made, in: scope)).0, in: scope)
        case let .change(change): return hold(try await answered(.changeSkill(id, change, in: scope)).0, in: scope, versionsOf: write.key)
        case let .rollBack(version, basis):
            return hold(try await answered(.rollBackSkill(id, to: version, over: basis, in: scope)).0, in: scope, versionsOf: write.key)
        case let .attach(channel):
            let (skill, at) = try await answered(.attachSkill(id, channel: channel))
            placeSetup(of: channel, at: at) { $0.attach(skill) }
            list(channel: channel, attached: true, on: id)
            return skill
        case let .detach(channel):
            let (_, at) = try await answered(.detachSkill(id, channel: channel))
            placeSetup(of: channel, at: at) { $0.detach(skill: id) }
            list(channel: channel, attached: false, on: id)
            return nil
        case .delete:
            _ = try await answered(.deleteSkill(id, in: scope))
            forget(skill: id, in: scope)
            skillVersions[write.key] = nil
            return nil
        }
    }

    /// `skill` in place of the one of its id held for `scope`, unless the one held was written after it (a read of someone else's
    /// later write landed while this write was on its way), or added where none is, the channels it is attached to kept where the
    /// answer lists none (a write's answer does not); its versions read again where held. It answers
    /// the write's own answer either way, for the page that asked.
    private func hold(_ skill: Skill, in scope: SkillScope, versionsOf key: SkillKey? = nil) -> Skill {
        if var list = heldSkills(scope) {
            if let place = list.firstIndex(where: { $0.id == skill.id }) {
                if !list[place].written(after: skill) { list[place] = skill.channels == nil ? skill.attached(to: list[place].channels) : skill }
            } else {
                list.append(skill)
            }
            setHeld(list, scope)
        }
        if let key, skillVersions[key] != nil { readSkillVersions(key) }
        return skill
    }

    /// The company skill `id` held listed as attached to `channel`, or no longer, as the write just answered made it, where the
    /// server lists its channels at all; the read the stream then asks for says the same.
    private func list(channel: String, attached: Bool, on id: String) {
        guard var skills = heldSkills(.company), let place = skills.firstIndex(where: { $0.id == id }), let listed = skills[place].channels else { return }
        var channels = listed.filter { $0.id != channel }
        if attached {
            guard let name = me?.channels.first(where: { $0.id == channel })?.name else { return }
            channels.append(SkillChannel(id: channel, name: name))
        }
        guard channels != listed else { return }
        skills[place] = skills[place].attached(to: channels)
        setHeld(skills, .company)
    }

    private func forget(skill id: String, in scope: SkillScope) {
        guard let list = heldSkills(scope) else { return }
        setHeld(list.filter { $0.id != id }, scope)
    }

    private func setHeld(_ list: [Skill], _ scope: SkillScope) {
        switch scope {
        case .company: foundations.skills = .read(list)
        case .personal: foundations.personalSkills = .read(list)
        }
    }
}
