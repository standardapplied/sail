import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook
import SailShell

/// The sections the window entry shows, each from the section's own parts, laid as the section
/// lays them: Channels as ``ChannelsView`` lays its sidebar, header, threads and thread; its Inbox
/// in place of the channel; Workspaces as ``WorkspacesView`` lays its panel and project.
@MainActor
extension GalleryEntry {
    /// Channels with `app` chosen and Fix the flaky upload test open: the sidebar, the channel's
    /// header over its threads, and the thread's header over its conversation and composer.
    static func channelsSection(look: Look, mono: LabelFont) -> Section {
        let sidebar = channelsSidebar(look: look, mono: mono)
        let header = ChannelHeader(name: "app", members: everyone, connection: .live, parts: ChannelPart.allCases, chosen: .threads, look: look, mono: mono) {}
        let threads = SailList(rowStyle: .list, look: look, mono: mono)
        threads.entries = channelThreads.map { .item(TwoLineRowCell.item(id: $0.id, $0.row, look: look)) }
        let thread = ThreadHeader(ThreadHeaderFacts(title: upload, parts: ThreadPart.offered(owner: true)), status: Status(state(.init(turn: true, agent: true)), stage: .inProgress), look: look, mono: mono)
        thread.task = ThreadTask(said: BoardWords.staged(.inProgress, claimant: "Ada"), offers: [.moveToReview, .moveToDone, .release])
        let rows = channelTalk.map { MessageRow($0, look: look, mono: mono) }
        let composer = ComposerView(ink: ChatInk(look: look, mono: mono))
        composer.show(Composer(verb: .send, stop: .stop, changes: false), placeholder: ThreadWords.reply, answering: false, queued: [], line: nil, ended: nil)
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

    /// Workspaces with the project tide chosen: the panel, its projects under the control plane's
    /// head, and tide's page of workspaces.
    static func workspacesSection(look: Look, mono: LabelFont, titles: TitleFont) -> Section {
        var model = WorkspacesModel(person: WorkspacesModel.Person(handle: me, admin: false, confirmed: true, controlPlane: "sail.example.com"), on: .mac)
        let projects = ["tide", "acme-billing", "onboarding"].map { ProjectSummary(name: $0, containerStatus: .known(.running), template: .known(.ready)) }
        _ = model.projectsListed(.success(ProjectList(projects: projects, total: projects.count)))
        let request = model.choose("tide")
        let rows = [("main", WorkspaceState.running, me), ("docs", .stopped, me), ("new", .frozen, me), ("grace", .error, "grace")].map { name, state, owner in
            WorkspaceRow(name: "tide-" + name, instance: "sail-ws-tide-" + name, state: .known(state), owner: owner)
        }
        model.listed(.success(WorkspaceList(project: "tide", workspaces: rows)), request: request, at: now)
        let panel = LeftPanel(look: look, mono: mono)
        panel.render(model.panel)
        let project = ProjectView(look: look, mono: mono, titleFont: titles)
        if case let .shown(_, .project(page)) = model.screen { project.render(page) }
        let laid = Laid(look: look, parts: [panel, project]) { size in
            let side = panel.chosenWidth
            return [(panel, NSRect(x: 0, y: 0, width: side, height: Double(size.height))), (project, NSRect(x: side, y: 0, width: Double(size.width) - side, height: Double(size.height)))]
        }
        return Section(view: laid, panel: { panel.chosenWidth }) { project.layoutSubtreeIfNeeded() }
    }

    /// The Channels sidebar: the Inbox with 2 open, the person's channels, This Mac.
    static func channelsSidebar(look: Look, mono: LabelFont) -> ChannelsSidebar {
        let sidebar = ChannelsSidebar(look: look, mono: mono)
        let channels = [
            ("app", ChannelRow(name: "app", unread: true)), ("web", ChannelRow(name: "web", unread: true)), ("design", ChannelRow(name: "design")),
            ("tasks", ChannelRow(name: "tasks", agentsPaused: true)), (ChannelsSidebar.thisMac, ChannelRow.thisMac()),
        ]
        sidebar.list.entries = [.item(SidebarRowCell.inbox(id: ChannelsSidebar.inbox, open: 2, look: look, mono: mono))]
            + channels.map { .item(SidebarRowCell.item(id: $0.0, $0.1, look: look, mono: mono)) }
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
            .mine(text: "Good, take the first. Run it ten times before you push.", sending: .sent),
        ]
    }
}
