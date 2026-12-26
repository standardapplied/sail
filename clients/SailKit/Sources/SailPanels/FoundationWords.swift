import Foundation
import SailAPI

/// The words of Configure on the phone, its pages of the company's computers, skills and integrations, and a channel's Environment
/// read there, each once; what the Mac's Configure says, said alike.
public enum FoundationWords {
    public static let configure = "Configure", company = "Company", agents = "Agents"
    public static let computers = "Computers", skills = "Skills", integrations = "Integrations", environment = "Environment"
    public static let cloud = "Cloud", yourMacs = "Your Macs", online = "Online", offline = "Offline"
    public static let auto = "Auto", off = "Off", everyChannel = "Every channel takes it"
    public static let byACommand = "MCP, a command its computer runs", overHTTP = "MCP, over HTTP"
    public static let running = "Agents are running", findSkill = "Find a skill"
    public static let noComputers = "No computers yet", noSkills = "No skills yet", noIntegrations = "No integrations yet"
    public static let noComputersSaid = "Cloud computers and your Macs that run the work show here."
    public static let noSkillsSaid = "Skills an admin adds are offered to the company’s agents."
    public static let noIntegrationsSaid = "Integrations an admin adds connect the company’s agents to other tools."
    public static let waitingOn = "Waiting for the server", tryAgain = "Try again"
    public static let between = " · "
    /// A channel's Environment, read on the phone and changed on the Mac.
    public static let changeOnMac = "Change the Environment on the Mac."
    public static let current = "Current", building = "Building", editing = "Being edited", noTemplate = "No template yet"
    public static let noTemplates = "No templates", size = "Size", template = "Template", readingEnvironment = "Reading the Environment"

    /// Why a page's list could not be read: "Sail can’t read the computers."
    public static func unread(_ what: String) -> String {
        "Sail can’t read the \(what.lowercased())."
    }

    /// What a page waits on, under its skeleton: "Reading the skills".
    public static func reading(_ what: String) -> String {
        "Reading the \(what.lowercased())"
    }

    /// No skill matches what was typed: "No skills match “tax”."
    public static func noMatch(_ typed: String) -> String {
        "No skills match “\(typed)”."
    }

    /// How many of a runner's computers run: "1 of 16 running".
    public static func running(_ active: Int, of most: Int) -> String {
        "\(active.formatted()) of \(most.formatted()) running"
    }

    /// How many computers are reached, at Configure's row end: "2 online"; "Offline" where none is; "0" where there are none.
    public static func online(_ count: Int, of all: Int) -> String {
        guard all > 0 else { return 0.formatted() }
        return count > 0 ? "\(count.formatted()) online" : offline
    }

    /// A runner's status word, one the app does not know of capitalised: "Online", "Draining".
    public static func status(_ status: Open<CompanyRunner.Status>) -> String {
        switch status {
        case .known(.online): online
        case .known(.offline): offline
        case let .unknown(word): word.prefix(1).uppercased() + word.dropFirst().replacingOccurrences(of: "_", with: " ")
        }
    }

    /// The company's agents, at the Agents row's foot: "9 agents · 2 working now"; "9 agents" where none works.
    public static func agents(_ count: Int, working: Int) -> String {
        let all = AgentWords.agents(count)
        return working > 0 ? all + between + "\(working.formatted()) working now" : all
    }

    /// A skill's version and when it last changed: "Version 3 · changed Today at 09:00".
    public static func version(_ version: Int?, changed: String?) -> String? {
        let parts = [version.map { "Version \($0)" }, changed.map { "changed " + $0 }].compactMap(\.self)
        guard !parts.isEmpty else { return nil }
        let line = parts.joined(separator: between)
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    /// A template's build under way: "Step 3 of 6 · started by Ada at 14:02"; "… started at 14:02" where who is not known.
    public static func building(step: Int, of steps: Int, by name: String?, at clock: String) -> String {
        let started = name.map { "started by \($0) at \(clock)" } ?? "started at \(clock)"
        return "Step \(min(max(step, 1), max(steps, 1))) of \(max(steps, 1))" + between + started
    }

    /// A channel's computer's size on one line: "4 cores · 8 GB memory".
    public static func size(cpu: Int, memory: String) -> String {
        EnvironmentWords.cores(cpu) + between + EnvironmentWords.size(memory) + " memory"
    }

    /// Its disk: "50 GB disk".
    public static func disk(_ disk: String) -> String {
        EnvironmentWords.size(disk) + " disk"
    }
}
