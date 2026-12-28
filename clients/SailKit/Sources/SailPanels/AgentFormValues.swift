import Foundation
import SailAPI

/// What of a company agent its edit page changes, one a field (WIRE.md 4zzd AE1: `slug` is made once from the name and never
/// changed, so it is none of these).
public enum AgentField: String, CaseIterable, Hashable, Sendable {
    case name, channel, instructions, prompt, approval, dailyBudget, budget, threadMode, runtime, agent, model, precheck, silent

    /// Its name in the sentence that says someone changed it.
    public var said: String {
        switch self {
        case .name: "its name"
        case .channel: "its home channel"
        case .instructions: "its instructions"
        case .prompt: "what it is asked each run"
        case .approval: "what it asks before"
        case .dailyBudget: "its spend a day"
        case .budget: "a run's budget"
        case .threadMode: "where it runs"
        case .runtime, .agent: "its engine"
        case .model: "its model"
        case .precheck: "its check"
        case .silent: "whether it says nothing"
        }
    }
}

/// The values of a company agent its edit page shows and the person changes: a new agent's defaults, or the routine's as the server
/// holds it, a field it leaves out read as the server's default (`runtime_kind` harness, no instructions, no model, no check, no
/// limit a day). `budgetCents` is nil where the server holds none.
public struct AgentValues: Equatable, Sendable {
    public var name = ""
    public var channelID: String?
    public var instructions = ""
    public var prompt = ""
    public var approval = Open<ApprovalPolicy>.known(.askOutbound)
    public var dailyBudgetCents = 0
    public var budgetCents: Int?
    public var threadMode = Open<Routine.ThreadMode>.known(.newThread)
    public var runtime = Open<RuntimeKind>.known(.harness)
    public var agent: String?
    public var model = ""
    public var precheck = ""
    public var silentOnNoop = false

    /// A new agent's: at home in `channel`, run by `agent`.
    public init(channel: String? = nil, agent: String? = nil) {
        channelID = channel
        self.agent = agent
    }

    public init(_ settings: RoutineSettings) {
        name = settings.name
        channelID = settings.channelID
        instructions = settings.instructions ?? ""
        prompt = settings.prompt
        approval = settings.approvalPolicy ?? .known(.askOutbound)
        dailyBudgetCents = settings.dailyBudgetCents ?? 0
        budgetCents = settings.budgetCents
        threadMode = settings.threadMode ?? .known(.newThread)
        runtime = settings.runtimeKind ?? .known(.harness)
        agent = settings.agent
        model = settings.model ?? ""
        precheck = settings.precheckCommand ?? ""
        silentOnNoop = settings.silentOnNoop ?? false
    }

    /// Whether `field` holds the same here as in `other`.
    public func same(_ field: AgentField, as other: Self) -> Bool {
        switch field {
        case .name: name == other.name
        case .channel: channelID == other.channelID
        case .instructions: instructions == other.instructions
        case .prompt: prompt == other.prompt
        case .approval: approval == other.approval
        case .dailyBudget: dailyBudgetCents == other.dailyBudgetCents
        case .budget: budgetCents == other.budgetCents
        case .threadMode: threadMode == other.threadMode
        case .runtime: runtime == other.runtime
        case .agent: agent == other.agent
        case .model: model == other.model
        case .precheck: precheck == other.precheck
        case .silent: silentOnNoop == other.silentOnNoop
        }
    }

    /// `field` as `other` holds it.
    public mutating func take(_ field: AgentField, from other: Self) {
        switch field {
        case .name: name = other.name
        case .channel: channelID = other.channelID
        case .instructions: instructions = other.instructions
        case .prompt: prompt = other.prompt
        case .approval: approval = other.approval
        case .dailyBudget: dailyBudgetCents = other.dailyBudgetCents
        case .budget: budgetCents = other.budgetCents
        case .threadMode: threadMode = other.threadMode
        case .runtime: runtime = other.runtime
        case .agent: agent = other.agent
        case .model: model = other.model
        case .precheck: precheck = other.precheck
        case .silent: silentOnNoop = other.silentOnNoop
        }
    }

    /// The fields that differ from `other`, in the page's order.
    public func changed(from other: Self) -> [AgentField] {
        AgentField.allCases.filter { !same($0, as: other) }
    }

    /// What a change sends of `fields`: each as it is here (a cleared instructions, model or check as `""`, which clears it); a word
    /// the app does not know, or a run's budget taken off, is not sent (the wire has no way to take a run's budget off).
    public func sent(_ fields: [AgentField]) -> RoutineFields {
        var sent = RoutineFields()
        for field in fields { put(field, in: &sent) }
        return sent
    }

    private func put(_ field: AgentField, in sent: inout RoutineFields) {
        switch field {
        case .name: sent.name = Self.trimmed(name)
        case .channel: sent.channelID = channelID
        case .instructions: sent.instructions = instructions
        case .prompt: sent.prompt = prompt
        case .approval: if case let .known(policy) = approval { sent.approvalPolicy = policy }
        case .dailyBudget: sent.dailyBudgetCents = dailyBudgetCents
        case .budget: sent.budgetCents = budgetCents
        case .threadMode: if case let .known(mode) = threadMode { sent.threadMode = mode }
        case .runtime: if case let .known(kind) = runtime { sent.runtimeKind = kind }
        case .agent: sent.agent = agent
        case .model: sent.model = Self.trimmed(model)
        case .precheck: sent.precheckCommand = precheck
        case .silent: sent.silentOnNoop = silentOnNoop
        }
    }

    /// What a create sends: every field a new agent sets, a slug made of its name, and `manual` as the routine's own trigger (its
    /// triggers are the rules sent after it).
    public func created(slug: String) -> RoutineFields {
        var fields = sent([.name, .channel, .prompt, .approval, .dailyBudget, .threadMode, .runtime, .silent])
        fields.slug = slug
        fields.trigger = .manual
        if !instructions.isEmpty { fields.instructions = instructions }
        if budgetCents != nil { fields.budgetCents = budgetCents }
        if agent != nil { fields.agent = agent }
        if !Self.trimmed(model).isEmpty { fields.model = Self.trimmed(model) }
        if !precheck.isEmpty { fields.precheckCommand = precheck }
        return fields
    }

    static func trimmed(_ words: String) -> String {
        words.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The slug a name makes, as the routine is known by once (WIRE.md 4zzd AE1): its letters and digits lowercased, their accents
    /// folded first ("Équipe" is "equipe"), every run of anything else one hyphen, none at either end; nil where nothing is left.
    public static func slug(of name: String) -> String? {
        var slug = ""
        var gap = false
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        for character in folded.lowercased().unicodeScalars {
            if character.isASCII, CharacterSet.alphanumerics.contains(character) {
                if gap, !slug.isEmpty { slug.append("-") }
                slug.unicodeScalars.append(character)
                gap = false
            } else {
                gap = true
            }
        }
        return slug.isEmpty ? nil : slug
    }

    /// Dollars as a person types them, read in their `locale`: its decimal separator and its grouping separator (in groups of three,
    /// before the decimal one alone), a currency sign and spaces let go: "20", "12.50", "1,000.50" in English, "12,50", "1.000,50" in
    /// German. Cents, or nil for anything that is no plain amount (a sign, more than two decimals, a lone separator, a grouping out
    /// of place) or past the server's most, never 0 for words that do not read.
    public static func cents(of dollars: String, locale: Locale) -> Int? {
        let decimal = locale.decimalSeparator ?? "."
        let grouping = locale.groupingSeparator ?? ","
        var plain = dollars.trimmingCharacters(in: .whitespaces)
        if let sign = locale.currencySymbol, plain.hasPrefix(sign) { plain = String(plain.dropFirst(sign.count)).trimmingCharacters(in: .whitespaces) }
        let halves = plain.components(separatedBy: decimal)
        guard (1 ... 2).contains(halves.count), let whole = halves.first else { return nil }
        let fraction = halves.count == 2 ? halves[1] : ""
        guard fraction.count <= 2, fraction.allSatisfy(\.isASCIIDigit), let units = wholeUnits(whole, grouping: grouping) else { return nil }
        guard !(units.isEmpty && fraction.isEmpty) else { return nil }
        guard units.count <= 7, let count = Int(units.isEmpty ? "0" : units) else { return nil }
        let cents = count * 100 + (Int(fraction.padding(toLength: 2, withPad: "0", startingAt: 0)) ?? 0)
        return cents <= mostCents ? cents : nil
    }

    /// The digits of a whole part, its grouping separators where they belong (after the first one to three digits, then every three):
    /// nil where they do not.
    private static func wholeUnits(_ whole: String, grouping: String) -> String? {
        guard !grouping.isEmpty, whole.contains(grouping) else { return whole.allSatisfy(\.isASCIIDigit) ? whole : nil }
        let groups = whole.components(separatedBy: grouping)
        guard let first = groups.first, (1 ... 3).contains(first.count) else { return nil }
        guard groups.allSatisfy({ $0.allSatisfy(\.isASCIIDigit) }), groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
        return groups.joined()
    }

    /// Cents as the field shows them to edit, in the person's `locale`: "20", "12.50" (or "12,50").
    public static func dollars(_ cents: Int, locale: Locale) -> String {
        guard cents % 100 != 0 else { return String(cents / 100) }
        return String(cents / 100) + (locale.decimalSeparator ?? ".") + String(format: "%02d", cents % 100)
    }

    /// What is typed as a spend a day: empty for no limit; an amount over nothing; never 0, which would read as no limit unasked.
    public static func daily(_ typed: String, locale: Locale) -> AmountTyped {
        if typed.trimmingCharacters(in: .whitespaces).isEmpty { return .empty }
        guard let cents = cents(of: typed, locale: locale) else { return .refused(AgentFormWords.notAnAmount) }
        return cents == 0 ? .refused(AgentFormWords.zeroDaily) : .cents(cents)
    }

    /// What is typed as a run's budget: an amount over nothing (WIRE does not say what 0 means); empty only where the server holds none
    /// (`held`), for the wire has no way to take one off.
    public static func perRun(_ typed: String, locale: Locale, held: Int?) -> AmountTyped {
        if typed.trimmingCharacters(in: .whitespaces).isEmpty { return held == nil ? .empty : .refused(AgentFormWords.runKept) }
        guard let cents = cents(of: typed, locale: locale) else { return .refused(AgentFormWords.notAnAmount) }
        return cents == 0 ? .refused(AgentFormWords.zeroRun) : .cents(cents)
    }

    /// The most a budget may be, in cents (WIRE.md 4zzd AE1).
    public static let mostCents = 100_000_000

    /// The most characters of instructions the server takes, and the count from which the page says how many are left.
    public static let mostInstructions = 32000, countFrom = 28000
    /// The most characters of a model's name the server takes.
    public static let mostModel = 128
}

/// A budget as typed in its field: nothing typed, an amount in cents, or why it cannot be taken.
public enum AmountTyped: Equatable, Sendable {
    case empty
    case cents(Int)
    case refused(String)

    /// Why it cannot be taken; nil where it can.
    public var problem: String? {
        if case let .refused(words) = self { words } else { nil }
    }
}

private extension Character {
    var isASCIIDigit: Bool {
        isASCII && isNumber
    }
}
