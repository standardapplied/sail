import Foundation
import SailAPI
import SailDesign

/// The words of the Agents page and of one agent's page, each once, as the Mac's Configure ▸ Agents will say them too.
public enum AgentWords {
    public static let title = "Agents"
    public static let needsYou = "Needs you", working = "Working", scheduled = "Scheduled", paused = "Paused", idle = "Idle"
    public static let coding = "Coding agents"
    public static let now = "Now", desk = "Desk thread", schedule = "Schedule", runs = "Recent runs", spend = "Spend today"
    public static let resume = "Resume", pause = "Pause", runNow = "Run now", openDesk = "Open desk thread", signIn = "Sign in"
    public static let showAll = "Show all", showMore = "Show more runs", tryAgain = "Try again", dismiss = "Dismiss"
    public static let companyPaused = "All agents are paused", resumeAll = "Resume all", pauseAll = "Pause all agents"
    public static let pauseAllSaid = "No agent starts a turn or a run until an admin resumes them."
    public static let empty = "No company agents yet"
    public static let emptySaid = "Agents you set up on your Mac show here, with what they are doing."
    public static let unread = "Sail can’t read the agents."
    public static let runsUnread = "Sail can’t read its runs."
    public static let noRuns = "No runs yet"
    public static let mentioned = "When mentioned in a thread"
    public static let signedIn = "Signed in", signedOut = "Signed out"
    public static let companyHeld = "Company agents are paused", running = "Already running"
    public static let heldWithCompany = "Paused with the company", due = "Due now"
    public static let finishing = "Its run is finishing"
    public static let spendDay = "Since 00:00 UTC"
    public static let routinesUnread = "Sail can’t read who owns them or what wakes them."
    public static let routineUnread = "Sail can’t read its owner, schedule or spend."
    public static let standingUnread = "Sail can’t check what you may change."
    public static let viewAgent = "View agent", pauseAllFailed = "Pause all agents did not take."
    /// What an act's button says while the person's write is on its way.
    public static let resuming = "Resuming", pausing = "Pausing", starting = "Starting"
    public static let pausingAll = "Pausing all agents", resumingAll = "Resuming all"
    /// This agent is no longer among the person's: what its page says in its place.
    public static let gone = "This agent is gone", goneSaid = "It was deleted, or it lives in a channel you left."

    /// Why Run now is not offered while a channel's agents are paused: "Agents in # app are paused".
    public static func channelHeld(_ channel: String?) -> String {
        channel.map { "Agents in # \($0) are paused" } ?? "Agents in its channel are paused"
    }

    /// Of a company agent whose owner must sign in for its own runs: "Ada needs to sign in to Claude Code"; "Its owner needs to sign in
    /// to Claude Code" where the person's name is not held. The People sheet's words.
    public static func needsSignIn(_ person: String?, to harness: String) -> String {
        (person ?? "Its owner") + " needs to sign in to " + harness
    }

    /// Of the person signed out of the harness a company agent runs on, so it cannot run in their threads (WIRE.md 4zj, P4):
    /// "Sign in to Claude Code to use it in your threads".
    public static func signInToUse(_ harness: String) -> String {
        "Sign in to \(harness) to use it in your threads"
    }
    public static let waitingOn = "Waiting for the server"
    public static let reading = "Reading the agents", readingRuns = "Reading its runs"

    /// What runs a company agent, as its page names its kind: "Company agent · Claude Code", "Company agent · Sail".
    public static func kind(runtime: String, harness named: String?) -> String {
        "Company agent · " + (runtime == "helios" ? "Sail" : named ?? "a coding agent")
    }

    /// A coding agent's sign-in, as its row says it: "Signed in · subscription", "Signed in · API key", "Signed out"; nil where the
    /// server cannot say (`signed_in: null`).
    public static func signIn(_ signedIn: Bool?, source: Open<CompanyAgent.AuthSource>?) -> String? {
        guard let signedIn else { return nil }
        guard signedIn else { return signedOut }
        return switch source {
        case .known(.subscription)?: "Signed in · subscription"
        case .known(.apiKey)?: "Signed in · API key"
        case .unknown?, nil: Self.signedIn
        }
    }

    /// Of a harness company agent whose own runs wait on the person's sign-in: "Needs your Claude Code sign-in".
    public static func needsYourSignIn(_ harness: String) -> String {
        "Needs your \(harness) sign-in"
    }

    /// Why a company agent is paused: the server's reason on one line; else how many runs failed in a row; else nil (a person paused it).
    public static func paused(reason: String?, failures: Int?) -> String? {
        let line = reason.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        if let line, !line.isEmpty { return line }
        guard let failures, failures > 0 else { return nil }
        return failures == 1 ? "A run failed" : "\(failures) runs failed in a row"
    }

    /// When a run is ahead, at a row's end: "in 40 min", "in 2 h", "in 3 d"; "now" when it is due.
    public static func ahead(_ at: Date, now: Date) -> String {
        let seconds = at.timeIntervalSince(now)
        return seconds < 60 ? "now" : "in " + Ago.span(seconds)
    }

    /// When the next run is, on one line: "Next run at 14:00", "Next run tomorrow at 08:30".
    public static func nextRun(_ at: Date, now: Date, calendar: Calendar) -> String {
        "Next run " + RoutineWords.when(at, now: now, calendar: calendar)
    }

    /// A run's status in words: "Completed", "Failed", "Nothing to report", "Skipped", "Stopped at the day’s spend", "Running".
    public static func run(_ status: Open<ChannelThread.Desk.Run.Status>) -> String {
        switch status {
        case .known(.queued): "Queued"
        case .known(.running): "Running"
        case .known(.waitingApproval): "Waiting on approval"
        case .known(.completed): "Completed"
        case .known(.noop): "Nothing to report"
        case .known(.skippedPrecheck): "Skipped"
        case .known(.failed): "Failed"
        case .known(.budgetExceeded): "Stopped at the day’s spend"
        case .known(.cancelled): "Cancelled"
        case let .unknown(word): word.prefix(1).uppercased() + word.dropFirst().replacingOccurrences(of: "_", with: " ")
        }
    }

    /// The glyph a run's status is drawn by: finished done, failed failed, under way working, waiting on approval waiting, quiet an
    /// open ring, stopped at the spend stopped, cancelled dropped.
    public static func glyph(_ status: Open<ChannelThread.Desk.Run.Status>) -> StatusGlyph {
        switch status {
        case .known(.completed): .done
        case .known(.failed): .failed
        case .known(.queued), .known(.running): .working
        case .known(.waitingApproval): .waiting
        case .known(.noop), .known(.skippedPrecheck), .unknown: .ready
        case .known(.budgetExceeded): .stopped
        case .known(.cancelled): .dropped
        }
    }

    /// How long a run took: "12 s", "4 min", "1 h"; nil while it runs.
    public static func duration(from start: Date, to end: Date?) -> String? {
        end.map { Ago.span($0.timeIntervalSince(start)) }
    }

    /// An amount of cents as money in `locale`, in US dollars (the server counts API spend in them): "$3.42".
    public static func money(_ cents: Int, locale: Locale = .current) -> String {
        (Decimal(cents) / 100).formatted(.currency(code: "USD").locale(locale))
    }

    /// The day's spend, with the cap where one is set: "$3.42 of $20.00"; "$3.42"; "Nothing" where none was spent and no cap.
    public static func spend(_ spent: Int?, of budget: Int?, locale: Locale = .current) -> String {
        let spent = money(spent ?? 0, locale: locale)
        guard let budget, budget > 0 else { return spent }
        return spent + " of " + money(budget, locale: locale)
    }

    /// Run now's question: "Run Chief of Staff now?".
    public static func runNowAsk(_ name: String) -> String {
        "Run \(name) now?"
    }

    /// What pays for a run by hand: the company's API key (Sail's own runtime), the person's own subscription or API key (a coding agent
    /// they own), or its owner's sign-in (a coding agent of another person's: what that is, the server does not say to the person).
    public enum Pays: Equatable, Sendable {
        case companyKey
        case yourSubscription(String)
        case yourKey(String)
        /// The person's own sign-in, of which the server says no source (signed out, or not known).
        case yourSignIn(String)
        case owners(String)
    }

    /// What a run costs and where it writes, under Run now's question: "It runs on the company’s API key, $3.42 spent today. It posts
    /// in its desk thread."
    public static func runNowSaid(pays: Pays, spent: Int?, desk: Bool, channel: String?, locale: Locale = .current) -> String {
        let today = spent.map { $0 > 0 ? ", \(money($0, locale: locale)) spent today" : "" } ?? ""
        let paid = switch pays {
        case .companyKey: "It runs on the company’s API key" + today + "."
        case let .yourSubscription(harness): "It runs on your \(harness) subscription."
        case let .yourKey(harness): "It runs on your \(harness) API key" + today + "."
        case let .yourSignIn(harness): "It runs on your \(harness) sign-in."
        case let .owners(harness): "It runs on its owner’s \(harness) sign-in."
        }
        let writes = desk ? "It posts in its desk thread." : channel.map { "It starts a new thread in # \($0)." } ?? "It starts a new thread."
        return paid + " " + writes
    }

    /// The letters of a company agent's tile: the first letters of its name's capitalised words, two at most, "Chief of Staff" as
    /// "CS"; the first two letters of its name where no word is capitalised.
    public static func initials(of name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        let capitals = words.compactMap(\.first).filter(\.isUppercase)
        return capitals.isEmpty ? String(name.prefix(2)).uppercased() : String(capitals.prefix(2))
    }

    /// A count of agents: "1 agent", "300 agents".
    public static func agents(_ count: Int) -> String {
        count == 1 ? "1 agent" : "\(count.formatted()) agents"
    }
}
