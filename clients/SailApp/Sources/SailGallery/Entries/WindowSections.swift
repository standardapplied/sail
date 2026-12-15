import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook
import SailSession
import SailShell

/// The places the window entry shows, each from the place's own parts, laid as ``ChannelsView`` lays them: a channel, its side
/// panel, header, threads and thread; the Inbox in place of the channel; Terminals, this Mac's listed in the side panel and the
/// chosen one under its header line; no channel yet, one empty state across the canvas.
@MainActor
extension GalleryEntry {
    /// Channels with `app` chosen and Fix the flaky upload test open: the sidebar, the channel's
    /// header over its threads, and the thread's header over its conversation and composer.
    static func channelsSection(look: Look, mono: LabelFont) -> Section {
        let sidebar = channelsSidebar(look: look, mono: mono)
        let header = ChannelHeader(name: "app", members: everyone, connection: .live, parts: ChannelPart.allCases, chosen: .threads, look: look, mono: mono)
        let threads = SailList(rowStyle: .list, look: look, mono: mono)
        threads.entries = channelThreads.map { .item(TwoLineRowCell.item(id: $0.id, $0.row, look: look)) }
        let thread = ThreadHeader(ThreadHeaderFacts(title: upload, parts: ThreadPart.offered(owner: true)), status: Status(state(.init(turn: true, agent: true)), stage: .inProgress), look: look, mono: mono)
        thread.said = [ThreadState.working.said, BoardWords.staged(.inProgress, claimant: "Ada"), ChannelWords.agent("Claude", for: "Ada")].compactMap(\.self).joined(separator: " · ")
        let rows = channelTalk.map { MessageRow($0, look: look, mono: mono) }
        let composer = ComposerView(ink: ChatInk(look: look, mono: mono))
        composer.show(Composer(verb: .send, stop: .stop), placeholder: ThreadWords.reply, answering: false, line: nil)
        let columns: @MainActor (NSSize) -> (sidebar: Double, threads: Double, rest: Double) = { ChannelsView.columns(Double($0.width), sidebar: sidebar.chosenWidth) }
        let ruled: @MainActor (NSSize) -> [Double] = { size in [columns(size).sidebar + columns(size).threads - Look.hairline] }
        let laid = Laid(look: look, parts: [sidebar, header, threads, thread, composer] + rows, rules: ruled) { size in
            let height = Double(size.height), top = ChannelHeaderMeasure.height, columns = columns(size), x = columns.sidebar + columns.threads
            return [
                (sidebar, NSRect(x: 0, y: 0, width: columns.sidebar, height: height)), (header, NSRect(x: columns.sidebar, y: 0, width: columns.threads + columns.rest, height: top)),
                (threads, NSRect(x: columns.sidebar, y: top, width: columns.threads - Look.hairline, height: threads.rect(ofRow: channelThreads.count - 1).maxY)),
            ] + conversation(thread, rows, composer, in: NSRect(x: x, y: top, width: columns.rest, height: height - top))
        }
        return Section(view: laid, panel: { sidebar.chosenWidth }) {
            sidebar.list.choose("app")
            threads.choose("upload")
        }
    }

    /// The Inbox in the channel's place beside the sidebar, its Inbox row chosen.
    static func inboxSection(look: Look, mono: LabelFont, titles: TitleFont) -> Section {
        let sidebar = channelsSidebar(look: look, mono: mono)
        let inbox = InboxView(look: look, mono: mono, titleFont: titles)
        inbox.show(.items(Array(inboxItems.prefix(5)), more: false, failed: nil))
        let laid = Laid(look: look, parts: [sidebar, inbox]) { size in
            let columns = ChannelsView.columns(Double(size.width), sidebar: sidebar.chosenWidth)
            return [(sidebar, NSRect(x: 0, y: 0, width: columns.sidebar, height: Double(size.height))), (inbox, NSRect(x: columns.sidebar, y: 0, width: columns.threads + columns.rest, height: Double(size.height)))]
        }
        return Section(view: laid, panel: { sidebar.chosenWidth }) {
            sidebar.list.choose(ChannelsSidebar.inbox)
            inbox.layoutSubtreeIfNeeded()
        }
    }

    /// Terminals: this Mac's three listed in the side panel under its name, zsh chosen, filling the canvas on the terminal's
    /// ground under its header line.
    static func terminalsSection(look: Look, mono: LabelFont) -> Section {
        let sidebar = ChannelsSidebar(look: look, mono: mono, defaults: .standard)
        sidebar.company = company.name
        let rows = [
            LocalTerminals.Row(session: "mac-1", title: "zsh", detail: "~/Projects/sail"), LocalTerminals.Row(session: "mac-2", title: "Home", detail: "Your home folder"),
            LocalTerminals.Row(session: "mac-3", title: "npm run dev", detail: "~/Projects/web · Ended 11:02 · exit 1"),
        ]
        sidebar.show(.terminals("Ada’s MacBook Pro", rows), inbox: 2, chosen: "mac-1")
        let header = TerminalsHeader()
        header.look = look
        header.words = (rows[0].title, rows[0].detail)
        let canvas = Laid(look: look, ground: Tint(look.palette.background), parts: []) { _ in [] }
        let laid = Laid(look: look, parts: [sidebar, header, canvas]) { size in
            let side = sidebar.chosenWidth, rest = max(Double(size.width) - side, 0), top = ChannelHeaderMeasure.height
            return [
                (sidebar, NSRect(x: 0, y: 0, width: side, height: Double(size.height))), (header, NSRect(x: side, y: 0, width: rest, height: top)),
                (canvas, NSRect(x: side, y: top, width: rest, height: max(Double(size.height) - top, 0))),
            ]
        }
        return Section(view: laid, panel: { sidebar.chosenWidth })
    }

    /// No channel yet: the side panel's Channels head with nothing under it, and one empty state across the canvas offering to
    /// create one.
    static func noChannelsSection(look: Look, mono: LabelFont, titles: TitleFont) -> Section {
        let sidebar = ChannelsSidebar(look: look, mono: mono, defaults: .standard)
        sidebar.company = company.name
        sidebar.show(.channels([]), inbox: 0, chosen: nil)
        let create = SailButton(ChannelWords.createAChannel, kind: .primary, look: look, target: nil, action: nil)
        let state = EmptyState(icon: .channel, title: ChannelWords.noChannels, body: ChannelWords.noChannelsBody, actions: [create], look: look, titleFont: titles)
        let laid = Laid(look: look, parts: [sidebar, state]) { size in
            let side = sidebar.chosenWidth
            return [(sidebar, NSRect(x: 0, y: 0, width: side, height: Double(size.height)))]
        }
        return Section(view: laid, panel: { sidebar.chosenWidth }) {
            let side = sidebar.chosenWidth
            ChannelsView.centre(state, in: NSRect(x: side, y: 0, width: max(Double(laid.bounds.width) - side, 0), height: Double(laid.bounds.height)))
        }
    }

    /// The side panel: the company's name, the Inbox with 2 open, Terminals, and the person's channels.
    static func channelsSidebar(look: Look, mono: LabelFont) -> ChannelsSidebar {
        let sidebar = ChannelsSidebar(look: look, mono: mono, defaults: .standard)
        sidebar.company = company.name
        let channels = [("app", "app", true, false), ("web", "web", true, false), ("design", "design", false, false), ("tasks", "tasks", false, true)].map { id, name, unread, paused in
            SidebarEntry.channel(SidebarChannel(id: id, name: name, unread: unread, agentsPaused: paused))
        }
        sidebar.show(.channels(channels), inbox: 2, chosen: nil)
        return sidebar
    }

    /// The room the conversation keeps over the composer, as the thread's conversation keeps it.
    static let conversationFoot = Look.Space.s

    /// The thread's parts in `pane`, as ``ThreadPane`` lays them: its header at the top, the
    /// composer at the foot in the chat column, the conversation standing on it.
    static func conversation(_ header: NSView, _ rows: [MessageRow], _ composer: ComposerView, in pane: NSRect) -> [(NSView, NSRect)] {
        let x = Double(pane.minX), width = Double(pane.width), column = ChatColumn(pane: width), room = ComposerView.room
        let composed = composer.fit(column.width + 2 * room), foot = Double(pane.maxY) - composed
        var laid: [(NSView, NSRect)] = [(header, NSRect(x: x, y: Double(pane.minY), width: width, height: ThreadHeaderMeasure.height))]
        laid.append((composer, NSRect(x: x + column.start - room, y: foot, width: column.width + 2 * room, height: composed)))
        var bottom = foot - Self.conversationFoot
        for (index, row) in rows.enumerated().reversed() {
            let height = row.fit(column.width)
            laid.append((row, NSRect(x: x + column.start, y: bottom - height, width: column.width, height: height)))
            bottom -= height + (index == 0 ? 0 : MessageRowMeasure.above(row.facts))
        }
        return laid
    }

    /// The channel's threads, newest first.
    static var channelThreads: [(id: String, row: TwoLineRow)] {
        [
            ("deploy", channelThread("Deploy the docs site", author: "grace", text: "Claude wants to run a command.", ago: 30, unread: true, .init(turn: true, askTo: me, agent: true))),
            ("upload", channelThread("Fix the flaky upload test", author: "ada", text: "The second chunk lands before the first is acknowledged.", ago: 60, unread: false, .init(turn: true, agent: true))),
            ("acme", channelThread("Quarterly numbers for Acme", author: "grace", text: "Can you check the revenue line before Friday?", ago: 1_800, unread: true, .init(stage: .ready))),
            ("bucket", channelThread("Rename the staging bucket", author: "grace", text: "Waits on Grace to say yes.", ago: 600, unread: false, .init(needs: "grace", stage: .inProgress))),
            ("nightly", channelThread("Nightly report", author: "ada", text: "The export failed: the bucket is read-only.", ago: 3_600, unread: false)),
            ("notes", channelThread("Write the release notes", author: "grace", text: "Merged.", ago: 172_800, unread: false, .init(stage: .done))),
        ]
    }

    /// A thread of `app` by `author`, its last line `text` `ago` seconds before now.
    static func channelThread(_ title: String, author: String, text: String, ago: Double, unread: Bool, _ facts: ThreadState.Facts = .init()) -> TwoLineRow {
        let last = ChannelThread.Last(seq: 4, author: author, text: text, at: now.addingTimeInterval(-ago))
        let thread = ChannelThread(
            id: "t", channelID: "app", title: title, visibility: .known(.channel), owner: me, participants: [me], last: last, lastReadSeq: unread ? 3 : 4,
            computer: .init(kind: .known(.workspace), state: .known(.running)), createdAt: now,
            task: facts.stage.map { ChannelThread.BoardTask(stage: .known($0), stageAt: now, needs: facts.needs ?? ChannelThread.BoardTask.nobody, accountable: me) }
        )
        return .thread(thread, author: name(author), state: state(facts), now: now)
    }

    /// The thread's conversation: Grace asks, Ada's agent answers, Ada replies.
    static var channelTalk: [MessageFacts] {
        [
            .said(by: grace, at: "10:42", text: "The upload test failed again on main. Can someone look?", grouped: false),
            .said(by: claude, at: "10:44", text: answer, grouped: false),
            .mine(by: "Ada", at: "10:45", text: "Good, take the first. Run it ten times before you push.", sending: .sent, grouped: false),
        ]
    }
}
