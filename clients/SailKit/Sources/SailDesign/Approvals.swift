import Foundation
import SailAPI

/// The words of a company agent's ask for leave, each once (WIRE.md section 4v, K3a): what its card asks and the words of its answers.
public enum ApprovalWords {
    /// A plan's question: "Start 3 sub-threads?".
    public static func start(_ count: Int) -> String {
        "Start \(SubThreadWords.count(count))?"
    }

    /// A post's question, where it would go: a thread by its title, or a channel.
    public static func reply(in title: String) -> String {
        "Reply in \(title)?"
    }

    public static func post(in channel: String) -> String {
        "Post in # \(channel)?"
    }

    /// A plan's answers, and a post's.
    public static let start = "Start", notNow = "Not now"
    public static let approveAndSend = "Approve and send", deny = "Deny"
    /// A post's answer that opens its words to edit before they are sent, and the sheet's Send and Cancel.
    public static let editFirst = "Edit first", send = "Send", cancel = "Cancel"

    /// The standing grant offered beside a post's answers: its routine posts to `channel` from now on without asking.
    public static func alwaysAllow(in channel: String) -> String {
        "Always allow in # \(channel)"
    }

    /// A planned thread's channel, where it is not the thread's own.
    public static func channel(_ name: String) -> String {
        "# \(name)"
    }
}

/// What a card shows of a company agent's ask for leave, where it asks for a thing the card can say whole: the threads a plan would
/// start, or the words a post would send and where. Anything else (``Approval/Action`` `spawn_thread`, `task_set`, `mcp_tool`, or one
/// this client does not know) has none, and its card asks in the ask's own words.
public struct ApprovalFacts: Equatable, Sendable {
    /// What it asks leave for.
    public enum Asks: Equatable, Sendable {
        /// To start these threads.
        case plan([Planned])
        /// To post `text`, in full, where `question` says.
        case post(text: String)
    }

    /// A thread a plan would start: its title, its agent's mark where the app has one, and its channel's name where the plan puts it
    /// in a channel other than the asking thread's.
    public struct Planned: Equatable, Sendable {
        public let title: String
        public let agent: ProgramMark?
        public let channel: String?

        public init(title: String, agent: ProgramMark? = nil, channel: String? = nil) {
            self.title = title
            self.agent = agent
            self.channel = channel
        }
    }

    public let asks: Asks
    /// The card's question: "Start 3 sub-threads?", "Reply in Northwind renewal?", "Post in # sales?".
    public let question: String
    /// The answer that allows it and the one that does not, in its own words.
    public let allow: String
    public let deny: String
    /// The standing grant's words where one is offered: the approval names its scope, a channel's posts (the one this app can
    /// say), and the ask's options take `allow_always`.
    public let alwaysAllow: String?

    public init(asks: Asks, question: String, allow: String, deny: String, alwaysAllow: String? = nil) {
        self.asks = asks
        self.question = question
        self.allow = allow
        self.deny = deny
        self.alwaysAllow = alwaysAllow
    }

    /// The card's facts of `approval`, asked in a thread of `channel` with its answers `options`; nil where the card cannot say it
    /// whole: another action, a plan of no threads, a post with no words or nowhere named to go.
    public init?(_ approval: Approval, channel: String?, options: [Open<ChatDecision>]) {
        switch approval.action {
        case .known(.spawnPlan):
            guard let plan = approval.spawnPlan, !plan.isEmpty else { return nil }
            let planned = plan.map { thread in
                let elsewhere = thread.channelID != nil && thread.channelID != channel
                return Planned(title: thread.title, agent: ProgramMark.of(agent: thread.agent), channel: elsewhere ? thread.channelName : nil)
            }
            self.init(asks: .plan(planned), question: ApprovalWords.start(plan.count), allow: ApprovalWords.start, deny: ApprovalWords.notNow)
        case .known(.postMessage):
            guard let text = approval.text, !text.isEmpty else { return nil }
            let question: String
            if let title = approval.targetThreadTitle, !title.isEmpty {
                question = ApprovalWords.reply(in: title)
            } else if let name = approval.targetChannelName, !name.isEmpty {
                question = ApprovalWords.post(in: name)
            } else {
                return nil
            }
            let scope = approval.alwaysAllowScope.flatMap { $0.kind == Approval.Scope.channelPosts ? $0.channelName ?? approval.targetChannelName : nil }
            let always = options.contains(.known(.allowAlways)) ? scope.map(ApprovalWords.alwaysAllow(in:)) : nil
            self.init(asks: .post(text: text), question: question, allow: ApprovalWords.approveAndSend, deny: ApprovalWords.deny, alwaysAllow: always)
        default:
            return nil
        }
    }
}
