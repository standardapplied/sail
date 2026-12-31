import Foundation
import SailAPI
import SailSession

/// A machine's token as its sheet shows it once (WIRE.md AE6): the machine's name, the token, and, where the server's tunnel is on, the
/// address it connects to and the server's command that connects it (4zze AG8), which holds the token and is as secret. The sheet's
/// alone: when it closes, nothing holds it. It never says the token in what it describes.
public struct RunnerTokenShown: Equatable, Sendable, Identifiable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let id: String
    public let name: String
    public let token: String
    public let connectURL: String?
    public let command: String?

    public init(_ enrolled: RunnerEnrolled) {
        id = enrolled.runner.id
        name = enrolled.runner.name
        token = enrolled.runnerToken
        connectURL = enrolled.connectURL.flatMap { $0.isEmpty ? nil : $0 }
        command = enrolled.connectCommand.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Said over what is to be copied: the command where there is one, else the token.
    public var shownOnce: String {
        command == nil ? ConnectorWords.tokenShownOnce : ConnectorWords.commandShownOnce
    }

    /// What the person does with it, in WIRE.md 4o's words.
    public var use: String {
        if command != nil { return ConnectorWords.commandUse }
        return connectURL == nil ? ConnectorWords.tokenUseNoAddress : ConnectorWords.tokenUse
    }

    /// The token as its page draws it (``FormWords/masked(_:)``): its copy takes it whole.
    public var masked: String {
        FormWords.masked(token)
    }

    /// The command as its page draws it, the token in it masked; one that does not hold the token as sent is not drawn at all.
    public var maskedCommand: String? {
        command.map { $0.contains(token) ? $0.replacingOccurrences(of: token, with: masked) : FormWords.masked($0) }
    }

    public var description: String {
        "\(name)'s token"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["id": id, "name": name], displayStyle: .struct)
    }
}

/// Enrolling a machine (`POST /v1/runners/enroll`, WIRE.md 4o, AE6): a cloud server (an admin's alone) or a Mac (any member who
/// writes), and its name. The phone enrolls a machine by showing its token for the person to use on that machine; it never enrolls
/// itself. It owns what may be chosen, what is valid, what is sent, and where the enrolment stands; its answer's token is handed to
/// the sheet that shows it once and kept nowhere here.
public struct RunnerEnrollDraft: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case editing
        case enrolling
    }

    public let offered: [CompanyRunner.Kind]
    public var kind: CompanyRunner.Kind { didSet { if kind != oldValue { refusal = nil } } }
    public var name: String { didSet { if name != oldValue { refusal = nil } } }
    public private(set) var step = Step.editing
    public private(set) var refusal: FieldProblem?

    /// For one standing as `standing`: a Mac for any member who writes, a cloud server too for an admin.
    public init(standing: AgentsStanding) {
        var offered: [CompanyRunner.Kind] = []
        if standing.writes, standing.unread == nil {
            offered.append(.mac)
            if standing.admin { offered.append(.cloud) }
        }
        self.offered = offered
        kind = offered.first ?? .mac
        name = ""
    }

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var allowed: Bool {
        offered.contains(kind)
    }

    public var enrolls: Bool {
        allowed && !trimmed.isEmpty && step == .editing
    }

    /// The page holds something to lose: a name typed, or an enrolment on its way, whose token is shown once and only on this page.
    public var holdsUnsaved: Bool {
        step == .enrolling || !trimmed.isEmpty
    }

    /// What the kind means, under its pick.
    public static func said(_ kind: CompanyRunner.Kind) -> String {
        switch kind {
        case .cloud: ConnectorWords.enrollCloudSaid
        case .mac: ConnectorWords.enrollMacSaid
        case .local: ConnectorWords.thisServer
        }
    }

    public static func title(_ kind: CompanyRunner.Kind) -> String {
        switch kind {
        case .cloud: ConnectorWords.enrollCloud
        case .mac: ConnectorWords.enrollMac
        case .local: ConnectorWords.thisServer
        }
    }

    /// A name of the kind's sort, as its field's placeholder.
    public static func namePrompt(_ kind: CompanyRunner.Kind) -> String {
        kind == .cloud ? "cloud-eu-2" : "Studio MacBook"
    }

    /// An enrolment asked: what it sends, or nil where none may be.
    public mutating func enroll() -> RunnerEnroll? {
        guard enrolls else { return nil }
        refusal = nil
        step = .enrolling
        return RunnerEnroll(name: trimmed, kind: kind)
    }

    /// The enrolment could not be sent (the session ended, or one is on its way): back to editing, nothing said.
    public mutating func unsent() {
        step = .editing
    }

    /// The enrolment answered: the token to show once where it took (the form is empty again), the server's words where it did not.
    public mutating func enrolled(_ answer: Result<RunnerEnrolled, SailError>) -> RunnerTokenShown? {
        step = .editing
        switch answer {
        case let .success(enrolled):
            name = ""
            return RunnerTokenShown(enrolled)
        case let .failure(error):
            refusal = FieldProblem(ConnectorWords.refusal(error), of: error)
            return nil
        }
    }
}
