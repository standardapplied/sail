import Foundation
import SailAPI

/// The words of Configure on the phone, its pages of the company's compute, skills and connectors, and a channel's Environment read
/// there, each once; what the Mac's Configure says, said alike.
public enum FoundationWords {
    public static let configure = "Configure", company = "Company", agents = "Agents"
    public static let compute = "Compute", skills = "Skills", connectors = "Connectors", environment = "Environment", environments = "Environments"
    public static let server = "Server", cloud = "Cloud", yourMacs = "Your Macs", online = "Online", offline = "Offline", draining = "Draining"
    public static let yours = "Yours", channels = "Channels"
    /// What a page lists, as its loader and its failure name them: "Reading the machines", "Sail can’t read the connectors."
    public static let machines = "machines"

    /// A channel as every row, pick list and field of Configure names it: "# deals".
    public static func channel(_ name: String) -> String {
        "# " + name
    }

    /// The lists a page draws two of, as its quiet line names one that could not be read.
    public static let companySkills = "the company’s skills", yourSkills = "your skills"
    public static let companyConnectors = "the company’s connectors", yourConnectors = "your connectors"
    public static let auto = "Auto", everyChannel = "Every channel takes it"
    public static let overHTTP = "MCP, over HTTP"
    public static let httpAPI = "An API, over HTTP", googleWorkspace = "Google Workspace", microsoft365 = "Microsoft 365"
    /// A connector whose grant lapsed: it needs the person, and why, as a state (its Sign in again comes with its own slice).
    public static let needsYou = "Needs you", signInEnded = "Its sign-in ended", disabled = "Disabled"
    public static let running = "Agents are running", findSkill = "Find a skill"
    public static let noCompute = "No machines yet", noSkills = "No skills yet", noConnectors = "No connectors yet"
    public static let noComputeSaid = "Cloud servers and your Macs that run the work show here."
    public static let noSkillsSaid = "Skills an admin adds are offered to the company’s agents."
    public static let noConnectorsSaid = "Connectors an admin adds connect the company’s agents to other tools."
    /// What a skill's page says where the skill is gone.
    public static let skillGone = "This skill is gone", skillGoneSaid = "It was deleted on the server."
    public static let waitingOn = "Waiting for the server", tryAgain = "Try again"
    public static let between = " · "
    /// A channel's Environment, read on the phone and changed on the Mac.
    public static let changeOnMac = "Change the Environment on the Mac."
    public static let current = "Current", building = "Building", editing = "Being edited", noTemplate = "No template yet"
    public static let noTemplates = "No templates", size = "Size", template = "Template", readingEnvironment = "Reading the Environment"

    /// Why a page's list could not be read: "Sail can’t read the machines."
    public static func unread(_ what: String) -> String {
        "Sail can’t read the \(what.lowercased())."
    }

    /// One of a page's two lists could not be read while the other was: "Sail can’t read your skills. Not found."
    public static func unread(_ part: String, _ words: String) -> String {
        let named = part.hasPrefix("the ") || part.hasPrefix("your ") ? part : "the " + part.lowercased()
        return "Sail can’t read \(named). \(words)"
    }

    /// What a page waits on, under its skeleton: "Reading the skills".
    public static func reading(_ what: String) -> String {
        "Reading the \(what.lowercased())"
    }

    /// No skill matches what was typed: "No skills match “tax”."
    public static func noMatch(_ typed: String) -> String {
        "No skills match “\(typed)”."
    }

    /// How many of a machine's sandboxes run: "3 of 16 sandboxes running".
    public static func running(_ active: Int, of most: Int) -> String {
        "\(active.formatted()) of \(most.formatted()) sandboxes running"
    }

    /// How many machines are reached, at Configure's row end: "2 online"; "Offline" where none is; "0" where there are none.
    public static func online(_ count: Int, of all: Int) -> String {
        guard all > 0 else { return 0.formatted() }
        return count > 0 ? "\(count.formatted()) online" : offline
    }

    /// A runner's status word, one the app does not know of capitalised: "Online", "Draining".
    public static func status(_ status: Open<CompanyRunner.Status>) -> String {
        switch status {
        case .known(.online): online
        case .known(.offline): offline
        case .known(.draining): draining
        case let .unknown(word): told(word)
        }
    }

    /// A connector's state, at its row's end: nothing while it is connected, Needs you once its grant lapsed, one the app does not
    /// know of capitalised ("Disabled").
    public static func status(_ status: Open<Connector.Status>) -> String? {
        switch status {
        case .known(.connected): nil
        case .known(.needsReauth): needsYou
        case .known(.disabled): disabled
        case let .unknown(word): told(word)
        }
    }

    /// What a connector reaches: "Google Workspace", "MCP, over HTTP"; a provider the app does not know of as the server names it.
    public static func provider(_ provider: Open<Connector.Provider>) -> String {
        switch provider {
        case .known(.httpAPI): httpAPI
        case .known(.googleWorkspace): googleWorkspace
        case .known(.microsoft365): microsoft365
        case .known(.customMCP): overHTTP
        case let .unknown(word): told(word)
        }
    }

    /// A word of the wire this app does not know, as a person reads it: "needs_review" as "Needs review".
    static func told(_ word: String) -> String {
        word.prefix(1).uppercased() + word.dropFirst().replacingOccurrences(of: "_", with: " ")
    }

    /// The company's agents, at the Agents row's foot: "9 agents · 2 working now"; "9 agents" where none works.
    public static func agents(_ count: Int, working: Int) -> String {
        let all = AgentWords.agents(count)
        return working > 0 ? all + between + "\(working.formatted()) working now" : all
    }

    /// A skill's version, when it last changed and who changed it, where each is known: "Version 3 · changed Today at 09:00 by Ada".
    public static func version(_ version: Int?, changed: String?, by name: String? = nil) -> String? {
        let who = name.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let when = [changed, who.map { "by " + $0 }].compactMap(\.self)
        let change = when.isEmpty ? nil : "changed " + when.joined(separator: " ")
        let parts = [version.map { "Version \($0)" }, change].compactMap(\.self)
        guard !parts.isEmpty else { return nil }
        let line = parts.joined(separator: between)
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    /// A template's build under way: "Step 3 of 6 · started by Ada at 14:02"; "… started at 14:02" where who is not known.
    public static func building(step: Int, of steps: Int, by name: String?, at clock: String) -> String {
        let started = name.map { "started by \($0) at \(clock)" } ?? "started at \(clock)"
        return "Step \(min(max(step, 1), max(steps, 1))) of \(max(steps, 1))" + between + started
    }

    /// The size of a channel's sandboxes on one line: "4 cores · 8 GB memory".
    public static func size(cpu: Int, memory: String) -> String {
        EnvironmentWords.cores(cpu) + between + EnvironmentWords.size(memory) + " memory"
    }

    /// Its disk: "50 GB disk".
    public static func disk(_ disk: String) -> String {
        EnvironmentWords.size(disk) + " disk"
    }
}
