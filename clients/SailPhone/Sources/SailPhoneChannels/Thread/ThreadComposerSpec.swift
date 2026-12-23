import Foundation
import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailSession

/// What a thread's composer says and offers, from what the store holds: the placeholder that says who hears a plain message, whether
/// the person may post, queue behind an open turn or stop it, and the line above it (why a reply is a comment, or the server's refusal
/// of the last stop). The Mac's wording, said once (`ThreadWords`).
struct ThreadComposerSpec: Equatable {
    var placeholder: String
    var canPost: Bool
    /// An agent's turn is open and the person directs it: what they send queues behind its step, and they may stop it.
    var sendOrQueue: Bool
    var canInterrupt: Bool
    var notice: String?
    /// A sub-thread whose agent answers the person: what they send takes it over from the agent that steers it from its parent,
    /// which the box says before they write ("Message to take over").
    var takesOver = false

    /// What the box says before the person writes in a sub-thread they take over by writing.
    static let takeOver = "Message to take over"

    /// The box's own words before the person writes: the short word, or that writing takes the sub-thread over.
    var shown: String {
        takesOver ? Self.takeOver : ThreadWords.compactMessage
    }

    /// The composer of an open thread: `screen` is the store's, `thread`, `channel` and `members` as it holds them.
    static func of(screen: ThreadScreen, thread: ChannelThread?, channel: Channel?, members: [Member], me: String?) -> ThreadComposerSpec {
        let facts = screen.composer
        let refused = facts.refused.flatMap(ChatWords.refusal)
        let said = placeholder(thread: thread, channel: channel, members: members, me: me, commentsOnly: facts.commentsOnly)
        let taking = takesOver(thread: thread, channel: channel, members: members, commentsOnly: facts.commentsOnly)
        return ThreadComposerSpec(
            placeholder: taking ? Self.takeOver : said,
            canPost: facts.canPost, sendOrQueue: facts.sendOrQueue, canInterrupt: facts.canInterrupt,
            notice: refused ?? (facts.commentsOnly ? ThreadWords.commentsOnly : nil), takesOver: taking
        )
    }

    /// What the composer says before the person writes in `thread`: where its agent hears them, the agent's name; else its channel,
    /// and that `@` brings an agent in where nobody would answer; Reply until the channel is read.
    static func placeholder(thread: ChannelThread?, channel: Channel?, members: [Member], me: String?, commentsOnly: Bool) -> String {
        guard let thread, let channel else { return ThreadWords.reply }
        if !commentsOnly, let agent = answering(thread.agent?.id, in: channel, members: members) { return ThreadWords.message(agent: agent) }
        return ThreadWords.message(channel.name, bringsAgent: bringsAgent(to: thread, in: channel, members: members, me: me))
    }

    /// Whether what the person sends in `thread` takes it over: it is a sub-thread (an agent started it from its parent and steers
    /// it), its agent hears a plain message, and the person directs it rather than comments.
    static func takesOver(thread: ChannelThread?, channel: Channel?, members: [Member], commentsOnly: Bool) -> Bool {
        guard let thread, thread.parentThreadID != nil, let channel, !commentsOnly else { return false }
        return answering(thread.agent?.id, in: channel, members: members) != nil
    }

    /// What the composer says before the person writes a new thread of `channel`: where its default agent answers, else that it is
    /// the first message.
    static func firstPlaceholder(channel: Channel?, members: [Member]) -> String {
        guard let channel, let agent = answering(channel.defaultAgent, in: channel, members: members) else { return ThreadWords.firstMessage }
        return ThreadWords.firstMessage(channel.name, agent: agent)
    }

    /// The name of `agent` where it answers a plain message in `channel`: its name as the members give it, while the channel
    /// offers it and its agents are not paused.
    private static func answering(_ agent: String?, in channel: Channel, members: [Member]) -> String? {
        guard let agent, !channel.agentsPaused else { return nil }
        return members.first { $0.id == agent && $0.kind == .known(.agent) && !$0.left }?.name
    }

    private static func bringsAgent(to thread: ChannelThread, in channel: Channel, members: [Member], me: String?) -> Bool {
        guard thread.agent == nil, (thread.agents ?? []).isEmpty, channel.defaultAgent == nil, !channel.agentsPaused else { return false }
        let reach = AgentReach(thread: AgentReach.Thread(thread), me: me)
        return members.contains { $0.kind == .known(.agent) && !$0.left && reach.takes($0.id, asksFirst: $0.asksFirst == true) }
    }

    /// The people and agents the composer's `@` offers over `members`: all but the person and those who left.
    static func mentions(_ members: [Member], me: String?) -> [Mentions.Pick] {
        Mentions.candidates(members, me: me)
    }

    /// The ids a message's words name, for the server to add or notify: each member once, in the order they stand.
    static func named(in text: String) -> [String] {
        MentionTokens.ids(in: text)
    }
}
