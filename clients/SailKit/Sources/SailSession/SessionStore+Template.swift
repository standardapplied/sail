import SailAPI

/// What the person asked of a channel's template (a build, or an edit opened, saved, discarded or taken over), kept until its
/// screen lets it go (``SessionStore/settleTemplateWrite()``): under way; taken, with the Environment the server answered, placed
/// where it is held, which says the verb begun (`building`, or the edit's phase) or, when there was nothing to begin, what stands,
/// and what the box then does comes by `environment.changed`; refused in the server's words, which began nothing; or not confirmed,
/// when no answer came, which may follow a verb the server began: the Environment's events say whether it did. The store never
/// sends one again by itself.
public struct TemplateWrite: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case underWay
        case taken(ChannelEnvironment)
        case refused(SailError)
        case unconfirmed(SailError)
    }

    public let channel: String
    public let ask: TemplateAsk
    public internal(set) var outcome = Outcome.underWay
}

extension SessionStore {
    /// Asks `ask` of `channel`'s template. Nothing is sent while one is under way, or unless the store ``asks``. Its answer places
    /// the Environment where it is held, at the answer's `Seq`, as a command's answer places what it carries (the class's rule).
    public func ask(template channel: String, _ ask: TemplateAsk) {
        guard asks, templateWrite?.outcome != .underWay else { return }
        templateWrite = TemplateWrite(channel: channel, ask: ask)
        onChange(.environment)
        spawn { [self] in
            let outcome: TemplateWrite.Outcome
            do throws(SailError) {
                let (told, at) = try await answered(try .template(ask, channel: channel))
                place(told, at: at, answer: true)
                outcome = .taken(told)
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                outcome = error.tookNothing ? .refused(error) : .unconfirmed(error)
            }
            guard templateWrite?.channel == channel, templateWrite?.outcome == .underWay else { return }
            templateWrite?.outcome = outcome
            onChange(.environment)
        }
    }

    /// The ask's outcome, its screen having said it: nothing more is said of it.
    public func settleTemplateWrite() {
        guard let write = templateWrite, write.outcome != .underWay else { return }
        templateWrite = nil
        onChange(.environment)
    }
}
