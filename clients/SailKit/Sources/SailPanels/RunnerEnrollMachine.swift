import Foundation
import SailAPI
import SailSession

/// One machine's page, opened from its row on Compute (WIRE.md 4o, 4zza, AE6): what it is (this server, a cloud server, the person's
/// Mac), whether it is reached, how many of its sandboxes run, its system and when it was last heard from where it said; and Revoke,
/// asked first, saying that sandboxes running on it are cut off (revocation is unconditional). The server itself is never revoked, nor
/// another person's Mac; a cloud server is an admin's to revoke. A machine no longer listed is gone.
public struct RunnerPageModel: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case reading
        case failed(String, mayTryAgain: Bool)
        case gone
        case shown
    }

    public struct Fact: Equatable, Sendable, Identifiable {
        public let title: String
        public let value: String

        public var id: String {
            title
        }
    }

    public let state: State
    public let title: String
    /// What it is, under its name; nothing where its name says it (This server).
    public let kind: String
    public let facts: [Fact]
    public let revocable: Bool
    public let revoking: Bool
    public let refusal: String?

    /// Machine `id` of `read`, for one standing as `standing` who is `me`; its revoke on its way (`revoking`) or refused (`refusal`).
    public init(
        _ id: String, read: PageRead<[CompanyRunner]>?, standing: AgentsStanding, me: String?, revoking: Bool = false, refusal: String? = nil,
        now: Date, timeZone: TimeZone = .current
    ) {
        let runner = read?.value?.first { $0.id == id }
        state = runner != nil ? .shown : FoundationPage.unlisted(read).map { unlisted in
            if case let .failed(words, again) = unlisted { .failed(words, mayTryAgain: again) } else { .reading }
        } ?? .gone
        title = runner?.name ?? ""
        let kind = runner.map(Self.kind) ?? ""
        self.kind = kind == title ? "" : kind
        facts = runner.map { Self.facts($0, now: now, timeZone: timeZone) } ?? []
        revocable = runner.map { Self.revocable($0, standing: standing, me: me) } ?? false
        self.revoking = revocable && revoking
        self.refusal = revocable ? refusal : nil
    }

    static func kind(_ runner: CompanyRunner) -> String {
        if runner.isLocal { return ConnectorWords.thisServer }
        return runner.kind == .known(.mac) ? ConnectorWords.yourMac : ConnectorWords.cloudServer
    }

    /// Only what it says: its status, its sandboxes, its system where reported, when last heard from where it was.
    static func facts(_ runner: CompanyRunner, now: Date, timeZone: TimeZone) -> [Fact] {
        let system = [runner.os, runner.arch].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
        var facts = [
            Fact(title: ConnectorWords.status, value: FoundationWords.status(runner.status)),
            Fact(title: ConnectorWords.sandboxes, value: FoundationWords.running(runner.activeComputers, of: runner.maxComputers)),
        ]
        if !system.isEmpty { facts.append(Fact(title: ConnectorWords.system, value: system)) }
        if let seen = runner.lastSeen {
            facts.append(Fact(title: ConnectorWords.lastSeen, value: EnvironmentWords.day(seen, now: now, timeZone: timeZone)))
        }
        return facts
    }

    /// The server itself never; another person's Mac never (nor one whose owner is not said); a cloud server by an admin; the
    /// person's own Mac by them.
    static func revocable(_ runner: CompanyRunner, standing: AgentsStanding, me: String?) -> Bool {
        guard !runner.isLocal, standing.writes, standing.unread == nil else { return false }
        switch runner.kind {
        case .known(.mac): return runner.ownerID != nil && runner.ownerID == me
        case .known(.cloud): return standing.admin
        case .known(.local), .unknown: return false
        }
    }

    /// The ask before a revoke: its title.
    public var revokeAsk: String {
        "Revoke \(title)?"
    }
}
