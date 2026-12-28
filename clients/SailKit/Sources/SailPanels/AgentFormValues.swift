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

    /// The slug a name makes, as the routine is known by once (WIRE.md 4zzd AE1): its letters and digits lowercased, every run of
    /// anything else one hyphen, none at either end; nil where nothing is left.
    public static func slug(of name: String) -> String? {
        var slug = ""
        var gap = false
        for character in name.lowercased().unicodeScalars {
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

    /// Dollars as a person types them ("20", "12.5", "$1,000") in cents; nil for words that are no amount, a negative one, more than two
    /// places of cents, or past the server's most (`100_000_000`).
    public static func cents(of dollars: String) -> Int? {
        let plain = dollars.filter { !"$, ".contains($0) }
        guard !plain.isEmpty, plain.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), plain.filter({ $0 == "." }).count <= 1 else { return nil }
        let parts = plain.split(separator: ".", omittingEmptySubsequences: false)
        let whole = Int(parts.first.map(String.init) ?? "") ?? 0
        let fraction = parts.count > 1 ? String(parts[1]) : ""
        guard fraction.count <= 2, whole <= mostCents / 100 else { return nil }
        let cents = whole * 100 + (Int(fraction.padding(toLength: 2, withPad: "0", startingAt: 0)) ?? 0)
        return cents <= mostCents ? cents : nil
    }

    /// Cents as the field shows them to edit: "20", "12.50".
    public static func dollars(_ cents: Int) -> String {
        cents % 100 == 0 ? String(cents / 100) : String(cents / 100) + "." + String(format: "%02d", cents % 100)
    }

    /// The most a budget may be, in cents (WIRE.md 4zzd AE1).
    public static let mostCents = 100_000_000

    /// The most characters of instructions the server takes, and the count from which the page says how many are left.
    public static let mostInstructions = 32000, countFrom = 28000
    /// The most characters of a model's name the server takes.
    public static let mostModel = 128
}
