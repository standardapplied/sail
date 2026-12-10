import Foundation
import SailAPI
@testable import SailSession

/// What the server holds for one person, read fresh over HTTP for what their store holds: their channels; for each channel whose
/// threads the store holds, every thread (all pages) and the members; and the open thread with every message.
struct LiveView {
    var me: Me
    var threads: [String: [ChannelThread]] = [:]
    var members: [String: [Member]] = [:]
    var thread: ChannelThread?
    var messages: [ChannelMessage] = []

    @MainActor
    static func read(for store: SessionStore, with client: SailClient) async throws -> LiveView {
        let channels = Array(store.threads.keys)
        let open = store.openThread
        var view = LiveView(me: try await client.read(.me).response)
        for channel in channels {
            var all: [ChannelThread] = []
            var next: String?
            repeat {
                let page = try await client.read(.threads(channel: channel, before: next, limit: 100)).response
                all += page.threads
                next = page.next
            } while next != nil
            view.threads[channel] = all
            view.members[channel] = try await client.read(.members(channel: channel)).response.members
        }
        if let open {
            view.thread = try await client.read(.thread(open)).response
            var before: Int?
            repeat {
                let page = try await client.read(.messages(thread: open, beforeSeq: before, limit: 100)).response.messages
                view.messages += page
                before = page.map(\.seq).min()
            } while (before ?? 1) > 1
            view.messages.sort { $0.seq < $1.seq }
        }
        return view
    }

    /// Every way `store` differs from `view`, in words that name both sides. A thread's `last_read_seq` the store does not know
    /// (nil) is taken as 0, as the store itself counts it unread; the `channel` a thread's answer carries is not compared, as no
    /// list holds it.
    @MainActor
    static func differences(_ store: SessionStore, _ view: LiveView) -> [String] {
        var found: [String] = []
        guard let me = store.me else { return ["the store holds no person"] }
        if me.person != view.me.person || me.server != view.me.server { found.append("me: store \(me.person) \(me.server), server \(view.me.person) \(view.me.server)") }
        if me.inboxOpen != view.me.inboxOpen { found.append("me.inbox_open: store \(me.inboxOpen), server \(view.me.inboxOpen)") }
        found += channels(me.channels, view.me.channels)
        for (channel, held) in store.threads.sorted(by: { $0.key < $1.key }) {
            found += list(channel, held, view.threads[channel] ?? [])
            let members = store.members[channel] ?? []
            let theirs = view.members[channel] ?? []
            if members != theirs {
                let order = members.count == theirs.count && Set(members.map(\.id)) == Set(theirs.map(\.id)) && members.allSatisfy(theirs.contains)
                found.append("members of \(channel): store \(members.map(Self.member)), server \(theirs.map(Self.member))\(order ? Self.orderOnly : "")")
            }
        }
        found += open(store, view)
        for outgoing in store.pending { found.append("pending: \(outgoing.clientID.rawValue) \(outgoing.into) failed \(String(describing: outgoing.failed))") }
        for (scope, error) in store.failed { found.append("failed: \(scope): \(error)") }
        for (key, error) in store.refusals { found.append("refusal kept: \(key): \(error)") }
        return found
    }

    /// The differences said once a kind, with how many there are and the first two of each: a kind is a line with its ids and
    /// numbers taken out.
    static func summary(_ found: [String]) -> String {
        var kinds: [(kind: String, lines: [String])] = []
        for line in found {
            let kind = line.replacing(/[0-9a-f]{8}-[0-9a-f-]{27}|[0-9]+/, with: "#")
            if let index = kinds.firstIndex(where: { $0.kind == kind }) { kinds[index].lines.append(line) } else { kinds.append((kind, [line])) }
        }
        return kinds.map { kind in
            (kind.lines.count > 1 ? ["\(kind.lines.count) of: \(kind.kind)"] : []) + kind.lines.prefix(2).map { "  \($0)" }
        }.flatMap(\.self).joined(separator: "\n")
    }

    /// The differences the live check has already reported, which a run counts and goes on past unless `SAIL_LIVE_STRICT` is
    /// set: a thread's `last_read_seq` the store holds behind the server's (a message the person wrote, on this device or
    /// another, or a channel read, does not raise it), a thread's `activity` one short (its first message does not raise it), and a
    /// preview cut at 280 characters where the server cuts at 280 Unicode scalars, a member who joined while the list was held
    /// put last where the server lists members by id, and a thread beyond the pages held that a message moved up, which the list
    /// does not show (a thread of one message, new, missing from the list is not among them).
    static func known(_ line: String) -> String? {
        guard Live.environment["SAIL_LIVE_STRICT"] == nil else { return nil }
        if let match = line.firstMatch(of: /: last_read_seq store ([0-9]+), server ([0-9]+)$/), Int(match.1)! < Int(match.2)! {
            return "a thread's read mark behind the server's"
        }
        if let match = line.firstMatch(of: /the server's newest [0-9]+ include .* \(activity [0-9]+, last ([0-9]+)\), which the store does not hold$/),
           Int(match.1)! > 1 {
            return "a thread beyond the pages held, moved up by a message, not listed"
        }
        if line.hasSuffix(orderOnly) {
            return "a channel's members in another order than the server's"
        }
        if line.hasSuffix(cutByCharacters) {
            return "a thread's preview cut at 280 characters, not 280 scalars"
        }
        if let match = line.firstMatch(of: /: activity store ([0-9]+), server ([0-9]+)$/), Int(match.1)! + 1 == Int(match.2)! {
            return "a thread's activity one short of the server's"
        }
        return nil
    }

    private static func channels(_ held: [Channel], _ theirs: [Channel]) -> [String] {
        var found: [String] = []
        let ids = Set(held.map(\.id)).union(theirs.map(\.id)).sorted()
        if held.count != Set(held.map(\.id)).count { found.append("me.channels: the store holds a channel twice: \(held.map(\.id))") }
        for id in ids {
            let mine = held.first { $0.id == id }
            let server = theirs.first { $0.id == id }
            guard let mine, let server else {
                found.append("me.channels: \(id) store \(mine.map(channel) ?? "absent"), server \(server.map(channel) ?? "absent")")
                continue
            }
            if mine.name != server.name || mine.agentsPaused != server.agentsPaused || mine.unread != server.unread {
                found.append("me.channels: \(id) store \(channel(mine)), server \(channel(server))")
            }
        }
        return found
    }

    private static func list(_ channel: String, _ held: [ChannelThread], _ theirs: [ChannelThread]) -> [String] {
        var found: [String] = []
        let ids = held.map(\.id)
        if ids.count != Set(ids).count { found.append("threads of \(channel): the store holds a thread twice: \(ids)") }
        let order = theirs.map(\.id).filter(Set(ids).contains)
        if order != ids { found.append("threads of \(channel): store order \(ids), server order \(order)") }
        let newest = theirs.prefix(ids.count).map(\.id)
        for id in newest where !ids.contains(id) {
            let thread = theirs.first { $0.id == id }
            found.append("threads of \(channel): the server's newest \(ids.count) include \(id) (activity \(thread?.activity ?? 0), last \(thread?.last.seq ?? 0)), which the store does not hold")
        }
        for thread in held {
            guard let server = theirs.first(where: { $0.id == thread.id }) else {
                found.append("threads of \(channel): the store holds \(thread.id), which the server does not list")
                continue
            }
            found += Self.thread("thread \(thread.id) in the list of \(channel)", thread, server)
        }
        return found
    }

    @MainActor
    private static func open(_ store: SessionStore, _ view: LiveView) -> [String] {
        guard let id = store.openThread else { return [] }
        guard let thread = store.thread, let server = view.thread else {
            return ["open thread \(id): store \(store.thread == nil ? "holds none" : "holds it"), server \(view.thread == nil ? "none" : "has it")"]
        }
        var found = Self.thread("open thread \(id)", thread, server)
        let seqs = store.messages.map(\.seq)
        guard let first = seqs.first else {
            return found + (view.messages.isEmpty ? [] : ["open thread \(id): the store holds no message, the server \(view.messages.count)"])
        }
        if seqs != Array(first ..< first + seqs.count) { found.append("open thread \(id): the store's seqs are not dense and once each: \(seqs)") }
        let theirs = view.messages.filter { $0.seq >= first }
        if theirs.map(\.seq) != seqs { found.append("open thread \(id): store seqs \(seqs), server seqs from \(first) \(theirs.map(\.seq))") }
        for (mine, server) in zip(store.messages, theirs) where mine != server {
            found.append("open thread \(id): message \(mine.seq): store \(message(mine)), server \(message(server))")
        }
        return found
    }

    private static func thread(_ what: String, _ held: ChannelThread, _ server: ChannelThread) -> [String] {
        let mine = fields(held), theirs = fields(server)
        return mine.indices.compactMap { index in
            guard mine[index].1 != theirs[index].1 else { return nil }
            let cut = mine[index].0 == "last.text" && String(String.UnicodeScalarView(held.last.text.unicodeScalars.prefix(280))) == server.last.text
            return "\(what): \(mine[index].0) store \(mine[index].1), server \(theirs[index].1)\(cut ? Self.cutByCharacters : "")"
        }
    }

    /// Said of members the store holds as the server does, in another order.
    static let orderOnly = " (the same members, in another order)"

    /// Said of a preview the store cut at 280 characters where the server cut at 280 Unicode scalars.
    static let cutByCharacters = " (the store's preview is 280 characters, the server's 280 scalars)"

    /// The thread's fields the check compares, by name; `last_read_seq` unknown is 0.
    private static func fields(_ thread: ChannelThread) -> [(String, String)] {
        [
            ("client_id", "\(thread.clientID?.rawValue ?? "none")"), ("channel_id", thread.channelID), ("title", thread.title),
            ("visibility", "\(thread.visibility)"), ("owner", thread.owner), ("participants", "\(thread.participants)"),
            ("last", "\(thread.last.seq) by \(thread.last.author) at \(thread.last.at.timeIntervalSince1970)"), ("last.text", "'\(thread.last.text)'"),
            ("activity", "\(thread.activity.map(String.init) ?? "none")"), ("last_read_seq", "\(thread.lastReadSeq ?? 0)"),
            ("computer", "\(thread.computer)"), ("created_at", "\(thread.createdAt.timeIntervalSince1970)"),
            ("agent", "\(String(describing: thread.agent))"), ("turn", "\(String(describing: thread.turn))"),
            ("ask", "\(String(describing: thread.ask))"), ("task", "\(String(describing: thread.task))"),
        ]
    }

    private static func channel(_ channel: Channel) -> String {
        "\(channel.name) unread \(channel.unread.map(String.init) ?? "unknown") paused \(channel.agentsPaused)"
    }

    private static func member(_ member: Member) -> String {
        "\(member.name)\(member.left ? " (left)" : "")"
    }

    private static func message(_ message: ChannelMessage) -> String {
        "{id \(message.id) client \(message.clientID?.rawValue ?? "none") by \(message.author) event \(message.event) kind \(message.kind) '\(message.text ?? "")'}"
    }
}
