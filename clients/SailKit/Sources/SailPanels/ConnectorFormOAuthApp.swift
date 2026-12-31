import Foundation
import SailAPI
import SailSession

/// The server's OAuth app of one provider, as its page sets it (WIRE.md 4y, AE5; an admin's alone): its client ID, its client secret,
/// write-only (one set is said Set and never shown; one is sent only where a new one is typed), and the address the provider sends the
/// person back to. It owns what is valid, what changed, what is sent, and where a save or a delete stands. A tenant and clearing the
/// secret (`clear_client_secret`) are not offered: no golden records either. An address held cannot be blanked: `PUT` omits a blank
/// one, which keeps it, so a blank field is refused in place rather than seeming to clear it.
public struct OAuthAppDraft: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public enum Step: Equatable, Sendable {
        case reading
        case editing
        case saving
        case deleting
    }

    public let provider: Connector.Provider
    public let allowed: Bool
    /// The app the server holds; nil until read, or where none is set.
    public private(set) var app: OAuthApp?
    public var clientID: String { didSet { if clientID != oldValue { refusal = nil } } }
    public var secret: String { didSet { if secret != oldValue { refusal = nil } } }
    public var redirect: String { didSet { if redirect != oldValue { refusal = nil } } }
    public private(set) var step = Step.reading
    public private(set) var refusal: FieldProblem?
    /// The apps could not be read: why, in the server's words.
    public private(set) var unread: String?

    public init(provider: Connector.Provider, standing: AgentsStanding) {
        self.provider = provider
        allowed = standing.admin && standing.writes && standing.unread == nil
        clientID = ""
        secret = ""
        redirect = ""
    }

    /// The apps read: this provider's, or none.
    public mutating func read(_ answer: Result<OAuthApps, SailError>) {
        switch answer {
        case let .success(apps):
            unread = nil
            hold(apps.oauthApps.first { $0.provider == .known(provider) })
        case let .failure(error):
            unread = ConnectorWords.refusal(error)
        }
    }

    private mutating func hold(_ held: OAuthApp?) {
        app = held
        clientID = held?.clientID ?? ""
        redirect = held?.redirectBaseURL ?? ""
        secret = ""
        step = .editing
    }

    /// A secret is held on the server: the field says Set.
    public var secretSet: Bool {
        app?.hasClientSecret == true
    }

    private var trimmedID: String {
        clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var typedSecret: String {
        secret.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedRedirect: String {
        redirect.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A client ID, a secret held or typed, and an address where one was held.
    public var valid: Bool {
        !trimmedID.isEmpty && (secretSet || !typedSecret.isEmpty) && redirectRefusal == nil
    }

    /// What the address field says where it was blanked: an address held is never cleared by a blank one.
    public var redirectRefusal: String? {
        guard trimmedRedirect.isEmpty, app?.redirectBaseURL?.isEmpty == false else { return nil }
        return ConnectorWords.enterAddress
    }

    /// Never the secret typed.
    public var description: String {
        "an OAuth app form for \(provider.rawValue)" + (secret.isEmpty ? "" : " with a secret typed")
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["provider": provider, "step": step, "secretSet": secretSet], displayStyle: .struct)
    }

    public var changed: Bool {
        trimmedID != (app?.clientID ?? "") || !typedSecret.isEmpty || trimmedRedirect != (app?.redirectBaseURL ?? "")
    }

    public var saves: Bool {
        allowed && valid && changed && step == .editing
    }

    /// Delete is offered: an app is held, and nothing is on its way.
    public var deletes: Bool {
        allowed && app != nil && step == .editing
    }

    public var holdsUnsaved: Bool {
        step != .reading && changed
    }

    /// A save asked: what it sends (the client ID always; the secret only where one is typed; the address where one is given).
    public mutating func save() -> OAuthAppChange? {
        guard saves else { return nil }
        refusal = nil
        step = .saving
        return OAuthAppChange(clientID: trimmedID, clientSecret: typedSecret.isEmpty ? nil : typedSecret, redirectBaseURL: trimmedRedirect.isEmpty ? nil : trimmedRedirect)
    }

    /// A delete asked (after the person confirmed it).
    public mutating func delete() -> Bool {
        guard deletes else { return false }
        refusal = nil
        step = .deleting
        return true
    }

    /// A save or a delete that could not be sent (the session ended, or another write of it is on its way): back to editing.
    public mutating func unsent() {
        if step == .saving || step == .deleting { step = .editing }
    }

    /// A save or a delete answered.
    public mutating func saved(_ answer: Result<OAuthApp, SailError>) {
        switch answer {
        case let .success(held): hold(held)
        case let .failure(error): failed(error)
        }
    }

    public mutating func deleted(_ answer: Result<NoContent, SailError>) {
        switch answer {
        case .success: hold(nil)
        case let .failure(error): failed(error)
        }
    }

    private mutating func failed(_ error: SailError) {
        step = .editing
        refusal = FieldProblem(ConnectorWords.refusal(error), of: error)
    }
}
