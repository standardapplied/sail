import Foundation
import SailAPI
import SailSession

/// Whose a new connector is: the company's or a channel's (an admin's alone, WIRE.md 4y), or the person's own (any member who writes).
public enum ConnectorWhose: Equatable, Hashable, Sendable {
    case company
    case channel(String?)
    case yours

    /// It is made through `/v1/me/connectors`.
    public var personal: Bool {
        self == .yours
    }

    /// What may be chosen of `supported` (a plugin's `supported_scopes`; every scope where none is given) by one standing as
    /// `standing`, in the order offered: Company, A channel, Yours.
    public static func offered(_ supported: [Open<Connector.Scope>]? = nil, standing: AgentsStanding) -> [ConnectorWhose] {
        guard standing.writes, standing.unread == nil else { return [] }
        let scopes = supported ?? Connector.Scope.allCases.map { .known($0) }
        var whose: [ConnectorWhose] = []
        if standing.admin, scopes.contains(.known(.company)) { whose.append(.company) }
        if standing.admin, scopes.contains(.known(.channel)) { whose.append(.channel(nil)) }
        if scopes.contains(.known(.person)) { whose.append(.yours) }
        return whose
    }

    /// Whose a new one starts as, of `offered`: channel `home`'s, where it is added from that channel and one may be a channel's, else
    /// the first.
    static func starting(_ offered: [ConnectorWhose], home: String?) -> ConnectorWhose {
        if let home, offered.contains(.channel(nil)) { return .channel(home) }
        return offered.first ?? .yours
    }

    /// The same choice, its channel aside: what a pick list compares.
    public var kind: Self {
        if case .channel = self { return .channel(nil) }
        return self
    }

    public var said: String {
        switch self {
        case .company: ConnectorWords.company
        case .channel: ConnectorWords.aChannel
        case .yours: ConnectorWords.yours
        }
    }
}

/// Someone else's write of the connector the person has open, over what they typed or a save refused for it (WIRE.md 4zze AG10): who
/// wrote it, by name where the server gives one, and when, which tells one write from the next.
public struct ConnectorNotice: Equatable, Sendable {
    public let who: String?
    public let at: Date?
    /// The write was the person's own, from another device.
    public let mine: Bool

    /// "Ada Lovelace changed this connector."; "You changed this connector on another device." for the person's own.
    public var words: String {
        ConnectorWords.changedBy(who, mine: mine)
    }
}

/// The form of an HTTP API or a custom MCP server's connector (WIRE.md 4y, 4x), made new from a preset of the catalog or edited: its
/// name (its slug made from the name, once, when it is made: the wire never changes a slug), whose it is (made new only), its recorded
/// `config` (an HTTP API's hosts, header and scheme; an MCP server's address) and its key, which is write-only: an edit says one is
/// set and never shows it, and sends one only where a new one is typed. It owns every decision: what is valid, what changed, what is
/// sent (only what changed, on a change), whether the person may, how a refusal lands on its field, and where a save stands.
public struct ConnectorDraft: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public enum Step: Equatable, Sendable {
        case editing
        case saving
    }

    /// A field a refusal may land on.
    public enum Field: String, CaseIterable, Sendable {
        case name, slug, hosts, header, scheme, address, key, channel
    }

    /// What a save sends.
    public enum Write: Equatable, Sendable {
        case create(ConnectorCreate, personal: Bool)
        case change(String, ConnectorChange, personal: Bool)
    }

    public let provider: Connector.Provider
    /// The connector edited, as last read; nil for a new one.
    public private(set) var editing: Connector?
    /// The `config` it started from (the preset's, or the connector's), so what the form does not show (default headers) is kept.
    private(set) var base: ConnectorConfig
    public let offered: [ConnectorWhose]
    public var name: String { didSet { if name != oldValue { letGo(.name, .slug) } } }
    public var whose: ConnectorWhose { didSet { if whose != oldValue { letGo(.channel) } } }
    public var hosts: String { didSet { if hosts != oldValue { letGo(.hosts) } } }
    public var header: String { didSet { if header != oldValue { letGo(.header) } } }
    public var scheme: String { didSet { if scheme != oldValue { letGo(.scheme) } } }
    public var address: String { didSet { if address != oldValue { letGo(.address) } } }
    /// A key typed; never one read.
    public var key: String { didSet { if key != oldValue { letGo(.key) } } }
    /// What the key field asks for: a preset's hint.
    public let keyHint: String?
    /// The name it opened with: a preset's, where it names an API.
    private let startedName: String
    public private(set) var step = Step.editing
    public private(set) var refusals: [Field: FieldProblem] = [:]
    /// The server's words for a save that did not take, where no field is named.
    public private(set) var refusal: FieldProblem?
    /// Someone else wrote the connector while the person holds something not saved, or a save was refused for their write: said, and
    /// a save asks before it goes over theirs.
    public private(set) var notice: ConnectorNotice?
    /// The person: a write of theirs from another device is told as theirs.
    public var me = Myself()
    /// Who the last refused save says wrote the connector, and when.
    private var movedBy: RowMoved?
    /// The connector read while a save was on its way: heard once the save is answered, which may be what it shows.
    private var waiting: Connector?
    /// The key a save on its way sent: one typed again meanwhile stays to be sent next.
    private var sentKey: String?

    /// A new connector of `provider`, from `preset` (its name and `config`) where one was chosen, for one standing as `standing`;
    /// `home`: the channel it is added from, whose it starts as.
    public init(new provider: Connector.Provider, preset: Plugin? = nil, standing: AgentsStanding, home: String? = nil) {
        self.provider = provider
        editing = nil
        base = preset?.defaultConfig ?? ConnectorConfig()
        offered = ConnectorWhose.offered(preset?.supportedScopes, standing: standing)
        whose = ConnectorWhose.starting(offered, home: home)
        name = preset.map { Self.presetName($0) } ?? ""
        startedName = name
        hosts = (base.allowedHosts ?? []).joined(separator: ", ")
        header = base.authHeader ?? ""
        scheme = base.authScheme ?? ""
        address = base.url ?? ""
        key = ""
        keyHint = preset?.credentialHint
    }

    /// `connector` edited, for one standing as `standing`.
    public init(editing connector: Connector, standing: AgentsStanding) {
        provider = connector.provider.known ?? .httpAPI
        editing = connector
        base = connector.config
        offered = ConnectorManaging.manages(connector, standing: standing) ? [Self.whose(of: connector)] : []
        whose = Self.whose(of: connector)
        name = connector.name
        startedName = name
        hosts = (base.allowedHosts ?? []).joined(separator: ", ")
        header = base.authHeader ?? ""
        scheme = base.authScheme ?? ""
        address = base.url ?? ""
        key = ""
        keyHint = nil
    }

    private static func whose(of connector: Connector) -> ConnectorWhose {
        switch connector.scope {
        case .known(.channel): .channel(connector.channelID)
        case .known(.person): .yours
        case .known(.company), .unknown: .company
        }
    }

    /// A preset's name, where it names an API ("Custom HTTP API" names none: the person names theirs).
    private static func presetName(_ preset: Plugin) -> String {
        preset.category == "custom" ? "" : preset.name
    }

    /// The person may save it: they may make it somewhere (made new), or they manage it (edited).
    public var allowed: Bool {
        !offered.isEmpty
    }

    /// Its slug: made once from its name when it is made, lower case, words joined by a dash; the connector's own when edited.
    public var slug: String {
        editing?.slug ?? Self.slug(of: name)
    }

    /// `name` as a slug: lower-case letters and digits, every run of anything else one dash, none at either end, at most 64 long.
    public static func slug(of name: String) -> String {
        var slug = ""
        for character in name.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                slug.append(character)
            } else if !slug.isEmpty, slug.last != "-" {
                slug.append("-")
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        return String(slug.prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// The hosts typed, one a comma, space or line apart.
    public var hostList: [String] {
        hosts.split { $0 == "," || $0.isWhitespace }.map(String.init)
    }

    /// The fields this provider's form shows.
    public var fields: [Field] {
        switch provider {
        case .customMCP: [.name, .address, .key]
        case .httpAPI: [.name, .hosts, .header, .scheme, .key]
        case .googleWorkspace, .microsoft365: [.name]
        }
    }

    /// Everything a save needs is there: a name that makes a slug, a channel where it is a channel's, an HTTP API's hosts, an MCP
    /// server's address over HTTPS.
    public var valid: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !slug.isEmpty else { return false }
        if case .channel(nil) = whose { return false }
        switch provider {
        case .customMCP: return URL(string: address.trimmingCharacters(in: .whitespaces))?.scheme?.lowercased() == "https"
        case .httpAPI: return !hostList.isEmpty
        case .googleWorkspace, .microsoft365: return true
        }
    }

    /// Something to save: anything at all for a new one; a change of what it holds, or a new key, for one edited.
    public var changed: Bool {
        guard let editing else { return true }
        return trimmedName != editing.name || config != editing.config || !typedKey.isEmpty
    }

    /// A save may be asked now.
    public var saves: Bool {
        allowed && valid && changed && step == .editing
    }

    /// The person typed something they would lose by leaving: for a new one, anything the form did not open with (a preset's own
    /// name and `config` are not theirs to lose).
    public var holdsUnsaved: Bool {
        guard editing == nil else { return changed }
        let opened = [startedName, (base.allowedHosts ?? []).joined(separator: ", "), base.authHeader ?? "", base.authScheme ?? "", base.url ?? ""]
        return !typedKey.isEmpty || zip([name, hosts, header, scheme, address], opened).contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) != $1 }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var typedKey: String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The `config` the form says: what it started from, with what it shows as typed; a header or scheme left empty is sent only
    /// where it started set (Linear's scheme is set empty on purpose).
    var config: ConnectorConfig {
        var config = base
        switch provider {
        case .customMCP: config.url = address.trimmingCharacters(in: .whitespaces)
        case .httpAPI: config.allowedHosts = hostList
        case .googleWorkspace, .microsoft365: return base
        }
        if config.url != base.url { config.cachedTools = nil }
        config.authHeader = Self.kept(header, started: base.authHeader)
        config.authScheme = Self.kept(scheme, started: base.authScheme)
        return config
    }

    private static func kept(_ typed: String, started: String?) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty && started == nil ? nil : trimmed
    }

    /// Whether a key is held (edited: the server's `credential_keys` names one): the field then says Set, never its value.
    public var keySet: Bool {
        editing?.credentialKeys.isEmpty == false
    }

    /// The name a typed key is sent under: the connector's own credential's where it holds one, `token` for a new one (as recorded).
    var credentialKey: String {
        editing?.credentialKeys.first ?? "token"
    }

    /// The write a refused save told of is not read yet: what the form holds is the connector before it.
    private var behind: Bool {
        guard let told = movedBy?.updatedAt, let held = editing?.updatedAt else { return false }
        return held < told
    }

    /// Whether Use theirs may be pressed: theirs is said and read, and no save is on its way.
    public var usesTheirs: Bool {
        notice != nil && step == .editing && !behind
    }

    /// A save asked: what it sends, or nil where none may be, or where someone else's change is said and `replaced`, the one the
    /// person chose to replace, is not it. A new connector sends its whole form; an edit only what changed, over the latest write the
    /// form was told of. A key typed goes with the address it was typed under where theirs is not read yet, never to one unseen.
    public mutating func save(replacing replaced: ConnectorNotice? = nil) -> Write? {
        guard saves, notice == replaced else { return nil }
        refusal = nil
        refusals = [:]
        step = .saving
        let credentials = typedKey.isEmpty ? nil : [credentialKey: typedKey]
        sentKey = key
        guard let editing else {
            let channel: String? = if case let .channel(id) = whose { id } else { nil }
            let create = ConnectorCreate(channel: channel, slug: slug, name: trimmedName, provider: provider, config: config, credentials: credentials)
            return .create(create, personal: whose.personal)
        }
        var change = ConnectorChange(expectedUpdatedAt: [editing.updatedAt, movedBy?.updatedAt].compactMap(\.self).max())
        if trimmedName != editing.name { change.name = trimmedName }
        if config != editing.config || (behind && credentials != nil) { change.config = config }
        change.credentials = credentials
        return .change(editing.id, change, personal: editing.personal)
    }

    /// The save could not be sent (the session ended, or another write of it is on its way): back to editing, nothing said.
    public mutating func unsent() {
        step = .editing
        hearWaiting()
    }

    /// The save took: an edit's form is of `connector`, as the server answered it, from here on.
    public mutating func saved(_ connector: Connector) {
        step = .editing
        if key == sentKey { key = "" }
        (sentKey, notice, movedBy, waiting) = (nil, nil, nil, nil)
        guard editing != nil else { return }
        editing = connector
        base = connector.config
    }

    /// The connector as the store holds it now. What the person did not change takes the new values. Where someone wrote it since the
    /// form was read (its `updated_at` moved) and the person holds anything not saved, a key typed too, the notice says who, and a
    /// save asks before it goes over their write: what changed may be a key, which no read says, or where the typed key would be sent.
    /// A save goes over the `updated_at` read (WIRE.md 4zze AG10), so nobody's change is undone unseen. The tools a test found are the server's, never the person's change or anyone's. A copy written before the one held (an
    /// earlier read landing late) is ignored; one read while a save is on its way waits for the save's answer.
    public mutating func arrived(_ fresh: Connector) {
        guard let held = editing, fresh.id == held.id, fresh != held, !fresh.written(before: held) else { return }
        guard step == .editing else { return waiting = fresh }
        let mineName = trimmedName != held.name, mineConfig = config.settings != held.config.settings
        editing = fresh
        base = fresh.config
        if !mineName { name = fresh.name }
        if !mineConfig { fill(from: fresh.config) }
        if !changed {
            notice = nil
        } else if fresh.updatedAt != held.updatedAt {
            notice = notice(by: fresh.updatedBy, name: fresh.updatedByName, at: fresh.updatedAt)
        }
    }

    private mutating func hearWaiting() {
        guard let fresh = waiting else { return }
        waiting = nil
        arrived(fresh)
    }

    /// A write by `by` at `at`, whoever made it named by the row or the last refusal.
    private func notice(by: String?, name: String? = nil, at: Date?) -> ConnectorNotice {
        ConnectorNotice(who: name ?? movedBy.flatMap { $0.updatedBy == by ? $0.updatedByName : nil } ?? by, at: at, mine: me.wrote(by))
    }

    /// The person let their changes go for the connector as last read (``usesTheirs``); one read newer after this is taken whole.
    public mutating func useTheirs() {
        guard let editing, usesTheirs else { return }
        name = editing.name
        fill(from: editing.config)
        key = ""
        notice = nil
        refusal = nil
        refusals = [:]
    }

    private mutating func fill(from config: ConnectorConfig) {
        hosts = (config.allowedHosts ?? []).joined(separator: ", ")
        header = config.authHeader ?? ""
        scheme = config.authScheme ?? ""
        address = config.url ?? ""
    }

    /// Never the key typed.
    public var description: String {
        "a connector form for \(slug)" + (key.isEmpty ? "" : " with a key typed")
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["provider": provider, "slug": slug, "step": step], displayStyle: .struct)
    }

    /// The save was refused: where someone else wrote the connector since, said in the notice; else on the field it names where the
    /// server names one this form shows, else under the form; the typed key stays, to be sent again.
    public mutating func refused(_ error: SailError) {
        step = .editing
        if let moved = error.moved { movedBy = moved }
        hearWaiting()
        if let moved = error.moved {
            if changed, notice == nil || behind { notice = notice(by: moved.updatedBy, at: moved.updatedAt) }
            return
        }
        guard case let .refused(refusal) = error, !refusal.fieldErrors.isEmpty else {
            self.refusal = FieldProblem(ConnectorWords.refusal(error))
            return
        }
        var placed: [Field: FieldProblem] = [:]
        var rest: [FieldError] = []
        for fieldError in refusal.fieldErrors {
            if let field = Self.field(fieldError.field) { placed[field] = FieldProblem(fieldError) } else { rest.append(fieldError) }
        }
        refusals = placed
        self.refusal = rest.isEmpty ? (placed.isEmpty ? FieldProblem(refusal.message) : nil) : FieldProblem.joined(rest.map { FieldProblem($0) })
    }

    /// The form's field the server's `field` names: its last part (`config.allowed_hosts` is the hosts).
    static func field(_ named: String) -> Field? {
        let last = named.split(separator: ".").last.map(String.init) ?? named
        switch last {
        case "name": return .name
        case "slug": return .slug
        case "allowed_hosts": return .hosts
        case "auth_header": return .header
        case "auth_scheme": return .scheme
        case "url": return .address
        case "credentials", "token": return .key
        case "channel_id": return .channel
        default: return nil
        }
    }

    /// The person typed into `fields` again: what was refused of them goes.
    private mutating func letGo(_ fields: Field...) {
        for field in fields { refusals[field] = nil }
    }
}

extension ConnectorConfig {
    /// What a person sets of it: the tools a test found aside.
    fileprivate var settings: Self {
        var settings = self
        settings.cachedTools = nil
        return settings
    }
}
