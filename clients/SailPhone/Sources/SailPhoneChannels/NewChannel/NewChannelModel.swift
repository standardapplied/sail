import Observation
import SailAPI
import SailDesign
import SailSession

/// What New channel does with the store, apart from how it draws, as the Mac's sheet does it (``NewChannelFacts`` says it for both):
/// the name is mended as it is typed where typing can mend it (``ChannelName/typed(_:)``: lowercase, a space a dash), what is left
/// of the wire's rule (WIRE.md section 2: `[a-z0-9][a-z0-9-]{0,63}`) that it breaks is said, and Create is off until it keeps it. Create asks the store to create the channel; while it is on its way the name is off. A refusal in the server's words
/// (nothing was made) is said under the name, which stays; Create again with the same name sends it again under the same client id,
/// and with another name lets the refused one go and creates anew. An outcome not known (the server may have made it) locks the name,
/// and Create asks again under the same client id. Once the server made it, ``made`` names it. Put away, it lets its create go to the
/// store (``SessionStore/discard(_:)``), which keeps one that may be the server's and asks again as its rule says.
@MainActor @Observable
final class NewChannelModel {
    /// A create sent, and the name it was sent with.
    struct Sent: Equatable {
        let clientID: ClientID
        let name: String
    }

    /// The name as typed, mended.
    private(set) var name: String
    private(set) var sent: Sent?
    @ObservationIgnored private let store: SessionStore

    init(store: SessionStore, name: String = "") {
        self.store = store
        self.name = ChannelName.typed(name)
    }

    /// The person typed `words` in the name: kept mended as typing can mend it.
    func type(_ words: String) {
        name = ChannelName.typed(words)
    }

    /// The sheet as the store stands: what it says of the create sent with the name as typed (a refusal only while the name is the
    /// one refused), and nothing under way while the store asks nothing of the server, which says why.
    var facts: NewChannelFacts {
        let outcome = sent.flatMap { $0.name == name ? store.outcome(of: $0.clientID) : nil }
        let stage: NewChannelFacts.Stage = switch outcome {
        case .underWay?: .creating
        case let .refused(words)?: .refused(words)
        case .unconfirmed?: .unconfirmed
        case .made?, nil: .typing
        }
        let closed = Self.closed(store)
        return NewChannelFacts(name: name, stage: closed == nil ? stage : .typing, closed: closed)
    }

    /// The channel the server made, by its id, once it answered.
    var made: String? {
        guard let sent, case let .made(id)? = store.outcome(of: sent.clientID) else { return nil }
        return id
    }

    /// Create: nothing unless the facts offer it; the create that failed under this name asked again; else a new one.
    func create() {
        guard facts.creates else { return }
        if let sent, facts.stage == .unconfirmed || sent.name == name && store.outcome(of: sent.clientID) != nil {
            store.retry(sent.clientID)
        } else {
            if let sent { store.discard(sent.clientID) }
            sent = store.createChannel(named: name).map { Sent(clientID: $0, name: name) }
        }
    }

    /// The sheet is put away, made or not: its create is let go to the store.
    func end() {
        if let sent { store.discard(sent.clientID) }
        sent = nil
    }

    /// Why nothing can be created now, in the connection's word; nil while the store asks the server.
    static func closed(_ store: SessionStore) -> String? {
        guard !store.asks else { return nil }
        let word: ChannelConnection = switch store.connection {
        case .needsUpdate: .needsUpdate
        case .signedOut, .stopped: .signedOut
        case .connecting, .live, .reconnecting: .reconnecting
        }
        return word.said
    }
}
