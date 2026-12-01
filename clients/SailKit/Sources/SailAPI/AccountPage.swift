import Foundation

/// What the Account view says (`first-impressions-mockup.html`, section 2): when the session ends
/// and whether soon, a row per passkey of the caller's own, a row per harness the server lists with
/// its key or how it signs in without one, what each removal asks, and what a group shows while its
/// first answer is awaited or its last call failed. Every name of a harness and of its sign-in is
/// the server's; no key's value or fingerprint is ever said.
public enum AccountPage {
    /// The calendar and the words dates are said in: the Mac's own, or fixed ones in a test.
    public struct Clock: Sendable {
        public let calendar: Calendar
        public let locale: Locale

        public init(calendar: Calendar = .current, locale: Locale = .current) {
            self.calendar = calendar
            self.locale = locale
        }

        func day(_ date: Date, year: Bool = true) -> String {
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.wide)
            return date.formatted(year ? style.year() : style)
        }

        func time(_ date: Date) -> String {
            date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute())
        }
    }

    /// The groups' list heads, and Try Again's word while a check is under way.
    public static let controlPlane = "Control plane", passkeysHead = "Passkeys", keysHead = "Keys", trying = "Trying"
    /// A row's detail while its removal is under way.
    public static let removing = "Removing"

    /// The control plane not answering, said in its group on `device`: what is so, then what to do.
    public static func unreachable(at host: String, on device: Device) -> [String] {
        ["Sail cannot reach \(host).", "Check that \(device.this) is on its network."]
    }

    /// When the session ends: how long is left, and `until`, its day and time, for the line's
    /// tooltip; under three days left it is `soon`; past its end, said as ended (the day, as the
    /// welcome says it), and `soon`, so Sign In Again shows.
    public struct Ending: Equatable, Sendable {
        public let said: String
        public let until: String?
        public let soon: Bool

        public init(said: String, until: String?, soon: Bool) {
            self.said = said
            self.until = until
            self.soon = soon
        }
    }

    public static func ending(_ until: Date, now: Date, clock: Clock = Clock()) -> Ending {
        guard until > now else { return Ending(said: "Your sign-in ended on \(clock.day(until, year: false)).", until: nil, soon: true) }
        let days = Int((until.timeIntervalSince(now) / 86_400).rounded(.down))
        let left = switch days {
        case 2...: "\(days) days left"
        case 1: "1 day left"
        default: "less than a day left"
        }
        return Ending(said: "Signed in · \(left)", until: "Until \(clock.day(until)), \(clock.time(until))", soon: days < 3)
    }

    /// What a removal asks before it is sent.
    public struct Question: Equatable, Sendable {
        public let title: String
        public let body: String

        public init(title: String, body: String) {
            self.title = title
            self.body = body
        }
    }

    /// A passkey of the caller's: its label, "This Mac" on the one this session signed in with
    /// (`current`), and when it was last used, or added before its first use.
    public struct PasskeyRow: Equatable, Sendable {
        public let id: String
        public let label: String
        public let current: Bool
        public let detail: String
        let device: Device

        /// Its detail as its row says it: "This Mac · last used today" on this Mac's own.
        public var said: String {
            current ? "\(device.thisAtStart) · \(AccountPage.lowered(detail))" : detail
        }

        public var removing: Question {
            Question(
                title: "Remove the passkey “\(label)”?",
                body: "It stops signing you in, and wherever it is signed in now signs out. Your other passkeys keep working."
            )
        }
    }

    /// A row per passkey, in the server's order: "Last used today", or "Added 12 November" before
    /// its first use, the day alone within this year.
    public static func passkeyRows(_ passkeys: [OwnPasskey], now: Date, clock: Clock = Clock(), on device: Device) -> [PasskeyRow] {
        let calendar = clock.calendar
        let day = { (date: Date) in clock.day(date, year: calendar.component(.year, from: date) != calendar.component(.year, from: now)) }
        return passkeys.map { passkey in
            let used = passkey.lastUsedAt.map { last in calendar.isDate(last, inSameDayAs: now) ? "today" : day(last) }
            let detail = used.map { "Last used \($0)" } ?? "Added \(day(passkey.createdAt))"
            return PasskeyRow(id: passkey.id, label: passkey.label, current: passkey.current, detail: detail, device: device)
        }
    }

    /// A harness's key, or its want of one: the harness's monogram and name, what the key is or how
    /// its sessions sign in without one, and the key's name (none for a row with no key).
    public struct KeyRow: Equatable, Sendable {
        public let agent: AgentDeclaration
        public let signIn: String?
        public let login: String?
        public let isDefault: Bool
        public let detail: String

        public var id: String {
            agent.harness + "\u{1F}" + (login ?? "")
        }

        public var display: String {
            agent.display
        }

        /// The first two letters of its name.
        public var monogram: String {
            String(agent.display.prefix(2))
        }

        /// It offers Add Key (no key in use) or Replace (the key in use); a key not in use offers
        /// Remove alone, so replacing a key never changes which one new sessions take.
        public var stores: Bool {
            login == nil || isDefault
        }

        /// What removing its key asks; nil for a row with no key.
        public var removing: Question? {
            guard let login else { return nil }
            guard isDefault else { return Question(title: "Remove the \(display) key “\(login)”?", body: Self.keepIt) }
            let after = signIn.map { "New \(display) sessions sign in with \(AccountPage.lowered($0)), and spec runs need a key again." }
                ?? "New \(display) sessions and spec runs need a key again."
            return Question(title: "Remove the \(display) key?", body: Self.keepIt + " " + after)
        }

        static let keepIt = "Sessions already running keep it until they end."
    }

    /// A row per harness the server lists, in its order: its default key ("API key “default”"), or
    /// "No key"; then a row for each further key of it, not in use. A key of a harness the server
    /// does not list has no row.
    public static func keyRows(_ agents: [KnownAgent], logins: [StoredLogin]) -> [KeyRow] {
        agents.flatMap { agent -> [KeyRow] in
            let declared = agent.declaration, signIn = agent.signIn?.name
            let kind = { (login: StoredLogin) in agent.kinds.first { $0.kind == login.kind }?.label ?? login.kind }
            let own = logins.filter { $0.harness == agent.name }
            let first = own.first(where: \.isDefault).map { login in
                KeyRow(agent: declared, signIn: signIn, login: login.name, isDefault: true, detail: "\(kind(login)) “\(login.name)”")
            } ?? KeyRow(agent: declared, signIn: signIn, login: nil, isDefault: false, detail: "No key")
            return [first] + own.filter { !$0.isDefault }.map { login in
                KeyRow(agent: declared, signIn: signIn, login: login.name, isDefault: false, detail: "\(kind(login)) “\(login.name)” · not in use")
            }
        }
    }

    /// `words` as they read inside a sentence: "Your Claude account" as "your Claude account".
    static func lowered(_ words: String) -> String {
        words.prefix(1).lowercased() + words.dropFirst()
    }

    /// What a group drew from its call: nothing yet (its first answer awaited, the drawing mark in
    /// its place), its last answer, and why its last call failed, said in place: the last answer is
    /// kept, dimmed, until a call answers again.
    public struct Answered<Value: Equatable & Sendable>: Equatable, Sendable {
        public private(set) var value: Value?
        public private(set) var failure: [String]?

        public init() {}

        public var waiting: Bool {
            value == nil && failure == nil
        }

        public var dimmed: Bool {
            value != nil && failure != nil
        }

        /// The call's answer, a failure said in the server's words or as the control plane at
        /// `place` failing.
        public mutating func take(_ answer: Result<Value, SailError>, at place: String) {
            switch answer {
            case let .success(value):
                self.value = value
                failure = nil
            case let .failure(error):
                failure = AccountPage.lines(error, at: place)
            }
        }
    }

    /// `error` as said where it happened: the server's words, or the control plane at `place` failing.
    public static func lines(_ error: SailError, at place: String) -> [String] {
        if case let .refused(refusal) = error { return refusal.lines }
        return [error.said(at: place)]
    }

    /// How you work's row (4l), and its choices as it names them, which New session's Form names
    /// its forms by.
    public static let howYouWork = "How you work"

    public static func form(_ form: FormPreference) -> String {
        switch form {
        case .chat: "Chat"
        case .terminal: "Terminal"
        case .both: "Both"
        }
    }

    /// How you work: the server's choice, the one shown while its save is under way, and why the
    /// last save failed, which puts the server's choice back. A value this app does not know is no
    /// choice, never sent over until the person chooses.
    public struct HowYouWork: Equatable, Sendable {
        public private(set) var answered = Answered<Preferences>()
        public private(set) var saving: FormPreference?
        public private(set) var refused: [String] = []
        /// How many saves were asked: a load asked before the latest is not taken.
        public private(set) var saves = 0

        public init() {}

        public var chosen: FormPreference? {
            if let saving { return saving }
            guard case let .known(form)? = answered.value?.sessionForm else { return nil }
            return form
        }

        /// Whether a choice can be made: the server's is shown, and no save is under way.
        public var choosable: Bool {
            answered.value != nil && saving == nil
        }

        /// What is said under the group: why the last save failed, else why the last load did.
        public var said: [String] {
            refused.isEmpty ? answered.failure ?? [] : refused
        }

        /// `form` chosen: what to keep, or nil when nothing is to be sent.
        public mutating func choose(_ form: FormPreference) -> Preferences? {
            guard choosable, form != chosen else { return nil }
            saving = form
            refused = []
            saves += 1
            return Preferences(sessionForm: .known(form))
        }

        public mutating func saved(_ answer: Result<Preferences, SailError>, at place: String) {
            saving = nil
            switch answer {
            case .success: answered.take(answer, at: place)
            case let .failure(error): refused = AccountPage.lines(error, at: place)
            }
        }

        /// The last save's refusal done with, as the page's other refusals are once out of view.
        public mutating func forgetRefusal() {
            refused = []
        }

        /// A load's answer, asked when ``saves`` stood at `asked`: false, dropped, when a save was
        /// asked since or is under way.
        @discardableResult
        public mutating func loaded(_ answer: Result<Preferences, SailError>, asked: Int, at place: String) -> Bool {
            guard asked == saves, saving == nil else { return false }
            answered.take(answer, at: place)
            return true
        }
    }
}
