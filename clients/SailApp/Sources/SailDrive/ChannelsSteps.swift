import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailPanels
import SailShell

extension Driver {
    /// The channels run's steps: the channels' stream written with recorded frames, and ended, as
    /// ``GoldenDesk`` serves it, and other routes answered by other recorded examples; what the
    /// Channels section says of its channels, its threads, its connection and the open thread; a
    /// thread chosen and a button of the thread pressed; and its columns at a size.
    func performChannels(_ step: Step) async -> (Bool, String)? {
        let view = shell.channels
        if let frames = step.streamFrames {
            guard let bytes = try? frames.map({ try $0.bytes() }) else { return (false, "a frame of \(frames.map(\.name)) is not recorded") }
            let reset = frames.contains { $0.name == "reset" }
            let written = await waitUntilAsync(step.seconds ?? 10) { await GoldenDesk.shared.write(bytes, reset: reset) }
            return (written, written ? "wrote \(frames.map(\.name).joined(separator: ", "))" : "no channels' stream was open to write \(frames.map(\.name))")
        }
        if step.streamEnds == true {
            await GoldenDesk.shared.endStream()
            return (true, "the channels' stream ended")
        }
        if let names = step.channelsSidebar {
            let panel = view.channelsPanel
            let said = { panel.lines.compactMap { line -> String? in
                guard case let .channel(_, row, _) = line else { return nil }
                return row.unconfirmed ? "\(row.name), not confirmed" : row.pending ? "\(row.name), creating" : row.unread ? "\(row.name), unread" : row.name
            } }
            let says = await waitUntil(step.seconds ?? 10) { said() == names }
            return (says, "the side panel says \(said()), chosen \(panel.chosen ?? "none"); \(names) wanted")
        }
        if let rows = step.threadsSay {
            let said = { view.channelsPanel.said(of: view.chosen ?? "") }
            let says = await waitUntil(step.seconds ?? 10) { said() == rows }
            return (says, "the threads say \(said()); \(rows) wanted")
        }
        if let word = step.channelHeaderSays {
            let said = { view.header.map { $0.connection.said ?? "" } }
            let says = await waitUntil(step.seconds ?? 10) { said() == word }
            return (says, "the header says \(said().map { "“\($0)”" } ?? "nothing, as there is none"); “\(word)” wanted")
        }
        if let said = step.subThreadsSay, let title = said.first {
            let panel = view.channelsPanel
            let under = { panel.lines.compactMap(\.thread).first { $0.row.title == title }.map { panel.said(under: $0.id) } }
            let says = await waitUntil(step.seconds ?? 10) { under() == Array(said.dropFirst()) }
            return (says, "under \(title) the panel says \(under().map { "\($0)" } ?? "nothing, as no row says it"); \(Array(said.dropFirst())) wanted")
        }
        if let counted = step.subThreadCount, counted.count == 2 {
            let panel = view.channelsPanel
            let count = { panel.lines.compactMap(\.thread).first { $0.row.title == counted[0] }.map { String($0.children) } }
            let says = await waitUntil(step.seconds ?? 10) { count() == counted[1] }
            return (says, "\(counted[0]) says \(count() ?? "nothing, as no row says it") sub-threads; \(counted[1]) wanted")
        }
        if let title = step.chooseThread {
            let panel = view.channelsPanel
            let id = { panel.lines.lazy.compactMap { line -> String? in
                switch line {
                case let .thread(facts, channel) where channel == view.chosen && facts.row.title == title: ShellIDs.thread(facts.id)
                case let .child(facts, channel, _, _) where channel == view.chosen && facts.row.title == title: ShellIDs.thread(facts.id)
                case let .note(note) where note.id == ChannelsPanelModel.noteID(view.chosen ?? "") && note.words == title: note.id
                default: nil
                }
            }.first }
            guard await waitUntil(step.seconds ?? 10, { id() != nil }), let row = id(), await press(row, within: step.seconds ?? 5).0 else {
                return (false, "no thread row says \(title): \(panel.said(of: view.chosen ?? ""))")
            }
            return (true, "pressed \(title); open \(panel.open ?? "none")")
        }
        if let name = step.chooseChannel {
            if shell.model.chosen != .home {
                guard await press(ShellIDs.destination(.home), within: step.seconds ?? 5).0, await waitUntil(step.seconds ?? 5, { self.shell.model.showsSidePanel && self.shell.model.chosen == .home }) else {
                    return (false, "Home on the rail could not be pressed to show its channels")
                }
            }
            let id = { view.channelsPanel.lines.lazy.compactMap { line -> String? in if case let .channel(id, row, _) = line, row.name == name { id } else { nil } }.first }
            guard await waitUntil(step.seconds ?? 10, { id() != nil }), let row = id(), await press(ShellIDs.channel(row), within: step.seconds ?? 5).0 else {
                return (false, "no channel row says \(name): \(view.channelsPanel.lines.map(\.id))")
            }
            let chosen = await waitUntil(step.seconds ?? 5) { view.chosen == row }
            return (chosen, "pressed \(name); the section shows \(view.chosen ?? "no channel")")
        }
        if let id = step.channelEmpty {
            do {
                try await GoldenDesk.shared.answerEmptyChannel(id)
                return (true, "channel \(id) holds no thread from now on")
            } catch {
                return (false, "the recorded pages: \(error)")
            }
        }
        if let done = await performThreadComputer(step) { return done }
        if let asked = step.channelsAsked {
            let reached = await waitUntilAsync(step.seconds ?? 10) { await GoldenDesk.shared.counts(of: Array(asked.keys)) == asked }
            return (reached, "asked \(await GoldenDesk.shared.counts(of: Array(asked.keys))); \(asked) wanted")
        }
        if let rightToLeft = step.channelsRightToLeft {
            Self.direct(view, rightToLeft: rightToLeft)
            view.changed([.me, .threads])
            view.layoutSubtreeIfNeeded()
            return (true, "the Channels section is laid out \(rightToLeft ? "right to left" : "left to right")")
        }
        if let done = await performThread(step) { return done }
        if let done = await performComposer(step) { return done }
        if let done = await performBoard(step) { return done }
        if let done = await performInbox(step) { return done }
        if let done = await performEnvironment(step) { return done }
        if let done = await performNewChannel(step) { return done }
        if let done = await performAddPeople(step) { return done }
        return nil
    }

    /// The thread pane's steps: a route answered by another recorded example, what the pane says, a button of it pressed, its composer
    /// given the keys, the banner over its rows; and the channels' session ended, after which nothing more of theirs is written.
    private func performThread(_ step: Step) async -> (Bool, String)? {
        let view = shell.channels
        if let answer = step.wireAnswers {
            do {
                try await GoldenDesk.shared.answerWire(answer)
                return (true, "\(answer.route) is answered by \(answer.folder ?? "wire")/\(answer.name) from now on")
            } catch {
                return (false, "the recorded example: \(error)")
            }
        }
        if let lines = step.threadSays {
            let says = await waitUntil(step.seconds ?? 10) { view.pane.said == lines }
            return (says, "the thread says \(view.pane.said); \(lines) wanted")
        }
        if let title = step.threadClick {
            view.layoutSubtreeIfNeeded()
            guard await waitUntil(step.seconds ?? 10, { view.pane.clickable(title) != nil }), let target = view.pane.clickable(title) else {
                return (false, "the thread shows no \(title): \(view.pane.said)")
            }
            if let button = target as? NSButton { return await press(button, named: "\(title) in the thread") }
            return (await click(target), "clicked \(title) in the thread")
        }
        if step.channelsSessionEnds == true {
            do {
                try await GoldenDesk.shared.endChannelsSession()
                return (true, "the channels' calls are refused as their session ended")
            } catch {
                return (false, "refusal-invalid-bearer-token: \(error)")
            }
        }
        if let written = step.channelsWritten {
            for _ in 0 ..< 200 {
                await Task.yield()
            }
            let since = await GoldenDesk.shared.channelsWrittenSinceTheEnd()
            return (since == written, "\(since.map(String.init) ?? "no session ended, so no") commands asked since the channels' session ended; \(written) wanted")
        }
        if let warns = step.threadWarns {
            let said = await waitUntil(step.seconds ?? 10) { (view.pane.banner != nil) == warns }
            return (said, "the thread \(view.pane.banner == nil ? "says no" : "says in a") banner that its read failed; \(view.pane.said)")
        }
        if step.threadClickComposer == true {
            view.layoutSubtreeIfNeeded()
            let field = view.pane.composerField
            guard !field.isHiddenOrHasHiddenAncestor, shell.window.makeFirstResponder(nil) else { return (false, "the composer is hidden, or the keys could not be taken from \(String(describing: shell.window.firstResponder))") }
            guard await click(field, at: NSPoint(x: field.bounds.midX, y: field.bounds.midY)) else { return (false, "the click into the composer was not made") }
            let took = await waitUntil(step.seconds ?? 5) { view.pane.composerHoldsKeys }
            return (took, took ? "the click put the keys in the composer" : "the click left the keys with \(String(describing: shell.window.firstResponder))")
        }
        if step.threadFocus == true {
            let took = await waitUntil(step.seconds ?? 5) { view.pane.focusComposer() }
            return (took, took ? "the composer has the keys" : "the composer could not take the keys: \(view.pane.showing)")
        }
        return nil
    }

    /// The board's steps: the channel's view chosen on its header's switch, what the board says, what a card's menu offers and an
    /// item of it chosen as a click on it chooses it, a button under a card pressed, a card clicked, and the open thread's task chip.
    private func performBoard(_ step: Step) async -> (Bool, String)? {
        let view = shell.channels, board = view.board.board
        let tile = { (title: String) in board.columns.lazy.flatMap(\.tiles).first { $0.facts.card.title == title } }
        if let named = step.channelPart {
            guard let part = ChannelPart.allCases.first(where: { "\($0)" == named }) else { return (false, "no view \(named)") }
            let shown = await waitUntil(step.seconds ?? 10) { view.pick(part) }
            return (shown, "the channel shows its \(view.part)")
        }
        if let columns = step.boardSays {
            let says = await waitUntil(step.seconds ?? 10) { board.said == columns }
            return (says, "the board says \(board.said); \(columns) wanted")
        }
        if let wanted = step.cardOffers, let title = wanted.first {
            let offered = { tile(title).map { $0.card.menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? [] } }
            let same = await waitUntil(step.seconds ?? 10) { offered() == Array(wanted.dropFirst()) }
            return (same, "\(title) offers \(offered().map { "\($0)" } ?? "nothing, as no card says it"); \(wanted.dropFirst()) wanted")
        }
        if let asked = step.cardDoes, let title = asked.first, let item = asked.last {
            let found = { tile(title)?.card.menu.flatMap { menu in menu.items.firstIndex { $0.title == item }.map { (menu, $0) } } }
            guard await waitUntil(step.seconds ?? 10, { found() != nil }), let (menu, index) = found() else { return (false, "no card \(title) offers \(item)") }
            menu.performActionForItem(at: index)
            return (true, "chose \(item) on \(title)")
        }
        if let asked = step.cardNoteClick, let title = asked.first, let words = asked.last {
            view.layoutSubtreeIfNeeded()
            let button = { tile(title)?.note?.action.flatMap { $0.title == words ? $0 : nil } }
            guard await waitUntil(step.seconds ?? 10, { button() != nil }), let target = button() else { return (false, "no card \(title) says \(words) under it") }
            return await press(target, named: "\(words) under \(title)")
        }
        if let title = step.chooseCard {
            view.layoutSubtreeIfNeeded()
            guard await waitUntil(step.seconds ?? 10, { tile(title) != nil }), let card = tile(title)?.card else { return (false, "no card says \(title): \(board.said)") }
            return (await click(card), "clicked \(title)")
        }
        if let name = step.boardMore {
            view.layoutSubtreeIfNeeded()
            let more = { board.columns.first { $0.facts.title == name }.flatMap { $0.more.isHidden ? nil : $0.more } }
            guard await waitUntil(step.seconds ?? 10, { more() != nil }), let button = more() else { return (false, "the column \(name) shows no Show more: \(board.said)") }
            return await press(button, named: "Show more in \(name)")
        }
        if let asked = step.cardMenu, asked.count == 3 {
            return await openCardMenu(on: asked[0], by: asked[1], choosing: asked[2], within: step.seconds ?? 10)
        }
        if let words = step.threadTask {
            let said = { view.pane.actions.task?.words ?? "" }
            let says = await waitUntil(step.seconds ?? 10) { said() == words }
            return (says, "the thread's ⋯ and header line say “\(said())” of its task; “\(words)” wanted")
        }
        if let wanted = step.threadOffers {
            let offered = { view.pane.actions.offered }
            let same = await waitUntil(step.seconds ?? 10) { offered() == wanted }
            return (same, "the thread's ⋯ offers \(offered()); \(wanted) wanted")
        }
        if let item = step.threadMenu {
            return await openThreadMenu(choosing: item, within: step.seconds ?? 10)
        }
        return nil
    }

    /// The open thread's ⋯ in its header pressed as VoiceOver presses it, and its item `item` chosen in the kit's menu once it shows.
    private func openThreadMenu(choosing item: String, within seconds: Double) async -> (Bool, String) {
        let actions = shell.channels.pane.actions
        guard await waitUntil(seconds, { actions.offered.contains(item) }) else { return (false, "the thread's ⋯ offers no \(item): \(actions.offered)") }
        guard await press(HeaderIDs.more, within: seconds).0 else { return (false, "the thread's ⋯ could not be pressed") }
        return await chooseInMenu(item, within: seconds, of: "the thread's ⋯")
    }

    /// The row titled `title` of the kit menu that shows chosen, once it shows; the menu then gone.
    func chooseInMenu(_ title: String, within seconds: Double, of trigger: String) async -> (Bool, String) {
        guard await waitUntil(seconds, { MenuPresenter.shown?.isOpen == true }), let shown = MenuPresenter.shown else { return (false, "\(trigger) opened no menu") }
        let menu = shown.submenu ?? shown
        guard let row = menu.items.compactMap(\.choice).first(where: { $0.title == title }) else {
            return (false, "\(trigger)'s menu offers \(menu.items.compactMap(\.choice?.title)), not \(title)")
        }
        menu.pick(row.id)
        let gone = await waitUntil(seconds) { MenuPresenter.shown == nil }
        return (gone, "chose \(title) from \(trigger)'s menu" + (gone ? "" : ", which stayed open"))
    }

    /// The menu of the card titled `title` opened by a real click on its ⋯, the pointer put over the card first, or by a right-click
    /// on the card, and its item `item` chosen once the menu itself says AppKit tracks it (``MenuTracked``).
    private func openCardMenu(on title: String, by way: String, choosing item: String, within seconds: Double) async -> (Bool, String) {
        let board = shell.channels.board.board
        shell.channels.layoutSubtreeIfNeeded()
        guard await waitUntil(seconds, { board.columns.lazy.flatMap(\.tiles).contains { $0.facts.card.title == title } }),
              let tile = board.columns.lazy.flatMap(\.tiles).first(where: { $0.facts.card.title == title }), tile.card.menu?.items.contains(where: { $0.title == item }) == true
        else { return (false, "no card \(title) offers \(item): \(board.said)") }
        let tracked = MenuTracked(titled: item)
        switch way {
        case "ellipsis":
            Hover.put(over: tile, true)
            guard !tile.more.isHidden, await click(tile.more) else {
                tracked.abandon()
                return (false, "\(title)'s ⋯ did not show under the pointer, or could not be clicked")
            }
        case "right-click":
            guard rightClick(NSPoint(x: tile.card.bounds.midX, y: tile.card.bounds.midY), in: tile.card) else {
                tracked.abandon()
                return (false, "no right-click could be made on \(title)")
            }
        default:
            tracked.abandon()
            return (false, "no way \(way) to open a menu")
        }
        let chose = await tracked.chosen(within: seconds, by: self)
        Hover.put(over: tile, false)
        guard chose else { return (false, "the \(way) on \(title) opened no menu; \(MenuBalance.shared.said)") }
        guard MenuBalance.shared.even else { return (false, "chose \(item) from \(title)'s menu, but a menu is left tracking: \(MenuBalance.shared.said)") }
        return (true, "chose \(item) from \(title)'s menu, opened by \(way)")
    }

    /// The inbox's steps: the count the rail's Inbox says, the rail's Inbox pressed, what the Inbox's side panel says, an act of a
    /// row performed and the acts it offers as VoiceOver finds them, a row pressed and its thread shown in the main surface, whether
    /// the store holds the inbox; and the thread open.
    private func performInbox(_ step: Step) async -> (Bool, String)? {
        let view = shell.channels, panel = view.inboxPanel
        let row = { (title: String) in panel.rows.first { $0.line.text == title }?.id }
        let found = { (title: String) async -> String? in
            await self.waitUntil(step.seconds ?? 10) { row(title) != nil } ? row(title) : nil
        }
        if let count = step.inboxRail {
            let said = { self.shell.model.inboxCount > 0 ? "\(self.shell.model.inboxCount)" : "" }
            let says = await waitUntil(step.seconds ?? 10) { said() == count }
            return (says, "the rail's Inbox says “\(said())”; “\(count)” wanted")
        }
        if step.chooseInbox == true {
            guard await press(ShellIDs.destination(.inbox), within: step.seconds ?? 10).0 else {
                return (false, "the rail's Inbox could not be pressed")
            }
            let shown = await waitUntil(step.seconds ?? 5) { view.inboxChosen && self.shell.model.showsSidePanel }
            return (shown, "the section shows \(view.inboxChosen ? "the inbox" : view.chosen ?? "no channel")")
        }
        if let rows = step.inboxSays {
            let says = await waitUntil(step.seconds ?? 10) { panel.said == rows }
            return (says, "the inbox says \(panel.said); \(rows) wanted")
        }
        if let asked = step.inboxAct, asked.count == 2 {
            guard let id = await found(asked[0]) else { return (false, "no inbox row says \(asked[0]): \(panel.said)") }
            return await perform(asked[1], on: ShellIDs.inboxItem(id), within: step.seconds ?? 10)
        }
        if let wanted = step.inboxOffers, let title = wanted.first {
            guard let id = await found(title) else { return (false, "no inbox row says \(title): \(panel.said)") }
            let offered = { (self.element(ShellIDs.inboxItem(id))?.accessibilityCustomActions?() ?? []).map(\.name) }
            let same = await waitUntil(step.seconds ?? 10) { offered().sorted() == wanted.dropFirst().sorted() }
            return (same, "\(title) offers \(offered()); \(wanted.dropFirst()) wanted")
        }
        if let title = step.chooseInboxItem {
            guard let id = await found(title), await press(ShellIDs.inboxItem(id), within: step.seconds ?? 10).0 else {
                return (false, "no inbox row says \(title) to press: \(panel.said)")
            }
            let shows = await waitUntil(step.seconds ?? 5) { view.inboxChosen && panel.open?.item == id && !view.pane.isHidden }
            return (shows, "pressed \(title); the Inbox \(view.inboxChosen ? "shows" : "is left for") \(panel.open.map { "item \($0.item)'s thread" } ?? "no thread")")
        }
        if let held = step.inboxHeld {
            let holds = await waitUntil(step.seconds ?? 5) { (self.shell.sessions?.inbox != nil) == held }
            return (holds, "the store \(shell.sessions?.inbox == nil ? "holds no" : "holds the") inbox")
        }
        if let wanted = step.threadQueueSays {
            let says = await waitUntil(step.seconds ?? 10) { view.pane.queueSaid == wanted }
            return (says, "the queued agents' rows say \(view.pane.queueSaid); \(wanted) wanted")
        }
        if let wanted = step.threadCommentsAre {
            let are = await waitUntil(step.seconds ?? 10) { view.pane.comments == wanted }
            return (are, "the thread's comments are \(view.pane.comments); \(wanted) wanted")
        }
        if let wanted = step.threadDraws {
            let draws = await waitUntil(step.seconds ?? 10) { view.pane.drawn.contains(wanted) }
            return (draws, "the thread draws \(view.pane.drawn); \(wanted.debugDescription) wanted among them")
        }
        if let wanted = step.threadMembersSay {
            let said: @MainActor () -> [String] = {
                guard let members = view.pane.header?.members else { return [] }
                return [String(members.count)] + ThreadHeader.items(members).map { item in
                    switch item {
                    case let .head(words): "head \(words)"
                    case .separator: "|"
                    case let .row(choice): [choice.title, choice.detail].compactMap(\.self).joined(separator: ": ")
                    }
                }
            }
            guard await waitUntil(step.seconds ?? 10, { said() == wanted }) else {
                return (false, "the thread's members say \(said().joined(separator: " | ")); \(wanted.joined(separator: " | ")) wanted")
            }
            let open: @MainActor @Sendable () -> Bool = { MenuPresenter.shown?.isOpen == true }
            guard await press(HeaderIDs.threadMembers, within: step.seconds ?? 5).0, await waitUntil(step.seconds ?? 5, open) else {
                return (false, "the thread's members' list did not open")
            }
            MenuPresenter.shown?.close()
            let closed = await waitUntil(step.seconds ?? 5) { !open() }
            return (closed, "the thread's members say \(said().joined(separator: " | ")), and their list opened and closed")
        }
        if let title = step.threadOpen {
            let open = { self.shell.sessions.flatMap { store in store.thread.flatMap { $0.id == store.openThread ? $0.title : nil } } }
            let opened = await waitUntil(step.seconds ?? 10) { open() == title && !view.pane.isHidden }
            return (opened, "the open thread is \(open().map { "“\($0)”" } ?? "none read"); “\(title)” wanted")
        }
        return nil
    }

    /// A right-click at `point` in `view` as a person makes one, its press and its release queued for the app: the press shows the
    /// view's menu, which the release leaves open. A press with no release is no person's click.
    func rightClick(_ point: NSPoint, in view: NSView) -> Bool {
        guard let window = view.window else { return false }
        let location = clickPoint(point, in: view)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .rightMouseDown ? 1 : 0
            )
        }
        guard let down = event(.rightMouseDown), let up = event(.rightMouseUp) else { return false }
        NSApp.postEvent(down, atStart: false)
        NSApp.postEvent(up, atStart: false)
        return true
    }

    /// New Channel's steps: its name typed as a person types it, a button of it pressed, and what it says read as facts.
    private func performNewChannel(_ step: Step) async -> (Bool, String)? {
        let asking = { self.shell.channels.newChannel.flatMap { $0.sheet.window.sheetParent == nil ? nil : $0 } }
        if let name = step.newChannelType {
            guard let up = asking(), let field = up.sheet.field?.field, await click(field) else { return (false, "no New channel to type into") }
            let editing = await waitUntil(step.seconds ?? 5) { (up.sheet.window.firstResponder as? NSTextView)?.delegate === field }
            guard editing, let editor = up.sheet.window.firstResponder as? NSTextView else { return (false, "a click on the name gave it no keys") }
            editor.selectAll(nil)
            for character in name {
                key(character)
                await Task.yield()
            }
            let typed = await waitUntil(step.seconds ?? 5) { field.stringValue == name }
            return (typed, "the name holds '\(field.stringValue)'; " + Self.facts(of: up).joined(separator: ", "))
        }
        if let title = step.newChannelClick {
            guard let up = asking(), let button = [up.sheet.confirm, up.sheet.cancel].first(where: { $0.title == title }) else {
                return (false, "New channel shows no \(title)")
            }
            return await press(button, named: title)
        }
        if let wanted = step.newChannelIs {
            let facts = { asking().map(Self.facts) ?? ["closed"] }
            let found = await waitUntil(step.seconds ?? 5) { Set(wanted).isSubset(of: facts()) }
            return (found, "New channel: " + facts().joined(separator: ", "))
        }
        return nil
    }

    /// New Channel as the drive reads it, a fact each.
    private static func facts(of asking: NewChannelSheet) -> [String] {
        let sheet = asking.sheet
        var facts = [sheet.confirm.isEnabled ? "Create on" : "Create off", "the name \(asking.name)"]
        if sheet.confirm.busyWord != nil { facts.append("Creating") }
        if sheet.field?.isEnabled == false { facts.append("the name off") }
        if let said = sheet.said.error { facts.append("says \(said)") }
        if let help = sheet.said.help { facts.append("help \(help)") }
        return facts
    }

    /// Add People's steps: opened from the members' list by clicks, its filter typed as a person types it, a button of it pressed,
    /// what it says read as facts, and the members' count on their button.
    private func performAddPeople(_ step: Step) async -> (Bool, String)? {
        let view = shell.channels
        let asking = { view.addPeople.flatMap { $0.sheet.window.sheetParent == nil ? nil : $0 } }
        if step.addPeopleOpen == true {
            guard await press(HeaderIDs.members, within: step.seconds ?? 5).0 else { return (false, "the members' button could not be pressed") }
            let chose = await chooseInMenu(ChannelWords.addPeople, within: step.seconds ?? 5, of: "the members' button")
            guard chose.0 else { return chose }
            let up = await waitUntil(step.seconds ?? 5) { asking() != nil }
            return (up, up ? "\(ChannelWords.addPeople) is up" : "\(ChannelWords.addPeople) did not come up")
        }
        if let words = step.addPeopleType {
            guard let up = asking(), let field = up.sheet.field?.field, await click(field) else { return (false, "no Add people to type into") }
            let editing = await waitUntil(step.seconds ?? 5) { (up.sheet.window.firstResponder as? NSTextView)?.delegate === field }
            guard editing, let editor = up.sheet.window.firstResponder as? NSTextView else { return (false, "a click on the filter gave it no keys") }
            editor.selectAll(nil)
            for character in words {
                key(character)
                await Task.yield()
            }
            let typed = await waitUntil(step.seconds ?? 5) { field.stringValue == words }
            return (typed, "the filter holds '\(field.stringValue)'; " + Self.facts(of: up).joined(separator: ", "))
        }
        if let title = step.addPeopleClick {
            guard let up = asking() else { return (false, "Add people shows no \(title)") }
            if let state = up.people.state, state.action?.title == title {
                NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
                let pressed = ShellIDs.element(SailControls.Kit.EmptyAction.identifier, in: state)?.accessibilityPerformPress?() == true
                return (pressed, pressed ? "pressed \(title)" : "\(title) could not be pressed")
            }
            guard let button = [up.sheet.confirm, up.sheet.cancel].first(where: { $0.title == title }) else {
                return (false, "Add people shows no \(title)")
            }
            return await press(button, named: title)
        }
        if let wanted = step.addPeopleIs {
            let facts = { asking().map(Self.facts) ?? ["closed"] }
            let found = await waitUntil(step.seconds ?? 5) { Set(wanted).isSubset(of: facts()) }
            return (found, "Add people: " + facts().joined(separator: ", "))
        }
        if let count = step.membersSay {
            let said = { view.header?.model.members.said }
            let says = await waitUntil(step.seconds ?? 10) { said() == count }
            return (says, "the members' button says \(said() ?? "nothing, as there is no header"); \(count) wanted")
        }
        if let how = step.membersListLetGo {
            let open: @MainActor @Sendable () -> Bool = { MenuPresenter.shown?.isOpen == true }
            guard let header = view.header, await press(HeaderIDs.members, within: step.seconds ?? 5).0, await waitUntil(step.seconds ?? 5, open) else {
                return (false, "the members' list did not open")
            }
            let place = header.superview, siblings = place?.subviews ?? [], below = siblings.firstIndex(of: header).flatMap { $0 > 0 ? siblings[$0 - 1] : nil }
            if how == "removed" { header.removeFromSuperview() } else { shell.show(Destination.tasks) }
            let closed = await waitUntil(step.seconds ?? 5) { !open() && !header.model.membersOpen }
            if how == "removed" {
                place?.addSubview(header, positioned: below == nil ? .below : .above, relativeTo: below)
            } else {
                shell.show(Destination.home)
            }
            return (closed, "the members' list is \(closed ? "closed" : "still open") once the section is \(how)")
        }
        return nil
    }

    /// Add People as the drive reads it, a fact each.
    private static func facts(of asking: AddPeopleSheet) -> [String] {
        let sheet = asking.sheet, facts = asking.facts, listed = facts.listed
        var said = [sheet.confirm.isEnabled ? "Add on" : "Add off", "the filter \(facts.filter)"]
        if sheet.confirm.busyWord != nil { said.append("Adding") }
        if sheet.field?.isEnabled == false { said.append("the filter off") }
        switch facts.place {
        case .reading: said.append("reading")
        case .rows: said.append("lists \(listed.map(\.name).joined(separator: ", "))")
        case let .said(words): said.append("states \(words)")
        case .failed: said.append("states \(ChannelWords.cantListPeople)")
        }
        if let chosen = listed.first(where: { $0.id == facts.chosen }) { said.append("chosen \(chosen.name)") }
        if let error = sheet.said.error { said.append("says \(error)") }
        if let help = sheet.said.help { said.append("help \(help)") }
        return said
    }

}

/// Every menu that began and ended tracking in the drive's run, counted from its start: whether one began and never ended, and
/// the last few, each its first item. A menu step holds that every menu it opened ended (``even``): one left tracking leaves AppKit
/// refusing every menu a button pops up after it.
@MainActor
final class MenuBalance: NSObject {
    static let shared = MenuBalance()
    private var begun = 0, ended = 0
    private var last: [String] = []

    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(began(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(ended(_:)), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    var said: String {
        "begun \(begun), ended \(ended), last \(last)"
    }

    /// Every menu that began has ended: no menu session is left open for the next menu to be refused by.
    var even: Bool {
        begun == ended
    }

    @objc private func began(_ note: Notification) {
        begun += 1
        record(true, note)
    }

    @objc private func ended(_ note: Notification) {
        ended += 1
        record(false, note)
    }

    private func record(_ begins: Bool, _ note: Notification) {
        last.append("\(begins ? "began" : "ended") \((note.object as? NSMenu)?.items.first?.title ?? "a menu with no items")")
        if last.count > 6 { last.removeFirst() }
    }
}

extension Step {
    /// A recorded frame of the channels' stream, `stream-<name>.json`, its `id` and the `event` of
    /// the message it carries given anew, that message's `seq`, and any of its object's fields, where
    /// these are set; the thread and channel it names, as a computer's change recorded of another
    /// thread told of one the drive holds; an agent's words frame its `index` and `text`.
    struct StreamFrame: Decodable {
        var name: String
        var id: Int?
        var thread: String?
        var channel: String?
        var seq: Int?
        /// Fields of the object it carries given anew, as another channel's added.
        var object: [String: String]?
        /// Numbers of the object it carries given anew, as a channel read's `read_up_to`.
        var numbers: [String: Int]?
        /// Values of the object it carries given anew, any JSON, by their path, its keys joined by dots (`template.editing.by`).
        var values: [String: JSONValue]?
        var index: Int?
        var text: String?

        func bytes() throws -> [UInt8] {
            try Wire.frame(name, id: id) { data in
                if let index { data["index"] = index }
                if let thread { data["thread_id"] = thread }
                if let channel { data["channel_id"] = channel }
                if let text { data["text"] = text }
                guard var object = data["object"] as? [String: Any] else { return }
                if let id, object["event"] != nil { object["event"] = id }
                if let seq { object["seq"] = seq }
                for (key, value) in self.object ?? [:] { object[key] = value }
                for (key, value) in numbers ?? [:] { object[key] = value }
                for (path, value) in values ?? [:] { JSONValue.set(value, at: path[...], in: &object) }
                data["object"] = object
            }
        }
    }
}

extension Driver {
    /// The open thread's drawers as a step says them: `closed` while none shows; else where they stand and what shows, from the
    /// conversation outward, `beside files terminal`, `in place files`, `expanded terminal`.
    static func side(_ pane: ThreadPane) -> String {
        let laid = pane.laid, shown = laid.drawers.map { "\($0.part)" }
        guard !shown.isEmpty else { return "closed" }
        return ([pane.expanded ? "expanded" : laid.inPlace == nil ? "beside" : "in place"] + shown).joined(separator: " ")
    }

    /// What the header of the open thread's newest drawer says after its name, as a step says it: its words in sight and what they
    /// mean on hover after " / "; "" while it says nothing, or no drawer shows.
    static func sideSays(_ pane: ThreadPane) -> String {
        pane.layoutSubtreeIfNeeded()
        guard let words = pane.front.flatMap({ pane.drawerHeaders[$0] })?.standingWords, !words.isHiddenOrHasHiddenAncestor else { return "" }
        return [words.stringValue, words.tip].compactMap(\.self).joined(separator: " / ")
    }

    /// The open thread's buttons in its header as a step says them, in order: each its words, `on` or `off`, `held` while its drawer
    /// shows, and why it is off: "Terminal off: Terminal: signed out", "More on".
    static func buttons(_ pane: ThreadPane) -> [String] {
        guard pane.header != nil else { return [] }
        let actions = pane.actions
        let drawers = actions.controls.map { control in
            "\(control.part.said) \(control.why == nil ? "on" : "off")" + (control.held ? " held" : "") + (control.why.map { ": \($0)" } ?? "")
        }
        return drawers + (actions.task == nil ? [] : ["\(ThreadWords.more) \(actions.moreOff == nil ? "on" : "off")" + (actions.moreOff.map { ": \($0)" } ?? "")])
    }

    /// View's items for the thread's parts in the live menu bar, as the menu bar would show them now: each its title, `on` with
    /// its key or `off` with none, and why it is off: "Show Terminal on ⌥⌘T", "Show Files off: Files: not connected".
    static func viewItems(_ shell: ShellApp) -> [String] {
        let view = NSApp.mainMenu?.items.first { $0.title == "View" }?.submenu
        let parts = (view?.items ?? []).filter { ($0.title.hasPrefix("Show ") || $0.title.hasPrefix("Hide ")) && ($0.title.hasSuffix(" Terminal") || $0.title.hasSuffix(" Files")) }
        return parts.map { (item: NSMenuItem) -> String in
            let on = shell.validateMenuItem(item)
            let key = item.keyEquivalent.isEmpty ? "" : " " + (Shortcut.said(item.keyEquivalent, option: true, command: true) ?? item.keyEquivalent)
            return "\(item.title) \(on ? "on" : "off")" + key + (item.toolTip.map { ": \($0)" } ?? "")
        }
    }

    /// The steps on the open thread's Files and Terminal: a drawer opened or closed by a click on its button in the band
    /// (`threadOpens`), or brought into sight by one where it does not show (`threadTab`), and closed by a press of its header's
    /// Close or Back, and how the drawers stand then; the band's buttons as they stand; the window made wide enough for a drawer to
    /// stand beside the conversation; what the newest drawer says in its place, and the terminal attached to its session on the
    /// runner's door and what it shows.
    func performThreadComputer(_ step: Step) async -> (Bool, String)? {
        let pane = shell.channels.pane
        let named = step.threadOpens ?? step.threadTab
        if let named {
            guard let part = ThreadPart.allCases.first(where: { "\($0)" == named }), part != .conversation else { return (false, "no drawer \(named)") }
            if step.threadTab != nil, pane.shows(part) { return (true, "\(part.said) shows already; the drawers are \(Self.side(pane))") }
            let offered: @MainActor @Sendable () -> Bool = { pane.header != nil && pane.actions.controls.contains { $0.part == part && $0.why == nil } }
            guard await waitUntil(step.seconds ?? 10, offered) else {
                return (false, "the header offers no \(part.said) to press: \(Self.buttons(pane))")
            }
            let was = Self.side(pane)
            guard await press(HeaderIDs.drawer(part), within: step.seconds ?? 5).0 else { return (false, "the thread's \(part.said) could not be pressed") }
            let moved = await waitUntil(step.seconds ?? 5) { Self.side(pane) != was }
            return (moved, "pressed \(part.said) in the header; the drawers are \(Self.side(pane))")
        }
        if let way = step.threadSideClose {
            shell.channels.layoutSubtreeIfNeeded()
            let header = pane.front.flatMap { pane.drawerHeaders[$0] }
            let button: SailButton? = switch way {
            case "close": header?.close
            case "back": header?.back
            default: nil
            }
            guard let button, !button.isHiddenOrHasHiddenAncestor else { return (false, "the newest drawer shows no \(way): the drawers are \(Self.side(pane))") }
            let was = Self.side(pane)
            let pressed = await press(button, named: "the drawer's \(way)")
            guard pressed.0 else { return pressed }
            let closed = await waitUntil(step.seconds ?? 5) { Self.side(pane) != was }
            return (closed, "\(pressed.1); the drawers are \(Self.side(pane))")
        }
        if let wanted = step.threadSideIs {
            let says = await waitUntil(step.seconds ?? 5) { Self.side(pane) == wanted }
            return (says, "the drawers are \(Self.side(pane)); \(wanted) wanted")
        }
        if let wanted = step.threadSideSays {
            let said = { Self.sideSays(pane) }
            let says = await waitUntil(step.seconds ?? 5) { said() == wanted }
            return (says, "the newest drawer's header says \"\(said())\"; \"\(wanted)\" wanted")
        }
        if let wanted = step.threadButtons {
            let says = await waitUntil(step.seconds ?? 10) { Self.buttons(pane) == wanted }
            return (says, "the thread's buttons in its header are \(Self.buttons(pane)); \(wanted) wanted")
        }
        if step.channelsWide == true {
            let view = shell.channels, frame = shell.window.frame
            let beside = ThreadDrawers.wants([.terminal])[0], chrome = Double(frame.width) - Double(view.bounds.width)
            let left = shell.window.screen?.visibleFrame.minX ?? frame.minX
            shell.window.setFrame(NSRect(x: left, y: frame.minY, width: beside + chrome, height: frame.height), display: true)
            shell.window.contentView?.layoutSubtreeIfNeeded()
            let short = beside - Double(view.bounds.width)
            if short > 0 {
                shell.window.setFrame(NSRect(x: left, y: frame.minY, width: Double(shell.window.frame.width) + short, height: frame.height), display: true)
                shell.window.contentView?.layoutSubtreeIfNeeded()
            }
            let card = Double(view.bounds.width)
            return (card >= beside, "the window is \(shell.window.frame.width) wide and the main surface \(card); \(beside) wanted beside the conversation")
        }
        if let wanted = step.viewItems {
            let said = { Self.viewItems(self.shell) }
            let says = await waitUntil(step.seconds ?? 5) { said() == wanted }
            return (says, "View's items for the thread's parts are \(said()); \(wanted) wanted")
        }
        if step.chordsOnce == true {
            func items(_ menu: NSMenu?) -> [NSMenuItem] {
                (menu?.items ?? []).flatMap { [$0] + items($0.submenu) }
            }
            let all = items(NSApp.mainMenu)
            let parts = all.filter { ["Show Terminal", "Hide Terminal", "Show Files", "Hide Files"].contains($0.title) }
            let chords = all.filter { item in
                !parts.contains(item) && item.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift]) == [.command, .option] && ["t", "f"].contains(item.keyEquivalent.lowercased())
            }
            let toolbar = all.filter { $0.action == #selector(NSWindow.toggleToolbarShown(_:)) || $0.action == #selector(NSWindow.runToolbarCustomizationPalette(_:)) }
            let once = parts.count == 2 && chords.isEmpty && toolbar.isEmpty
            return (once, "the live menu bar holds \(parts.map(\.title)) for the thread's parts, \(chords.map(\.title)) more on ⌥⌘T or ⌥⌘F, and \(toolbar.map(\.title)) for the toolbar")
        }
        if let words = step.threadStated {
            let stated = { pane.stated ?? pane.front.flatMap { pane.stated(in: $0) } }
            let says = await waitUntil(step.seconds ?? 10) { (stated() ?? "") == words }
            return (says, "the thread says \(stated().map { "“\($0)”" } ?? "nothing") in place of its newest drawer")
        }
        if let words = step.threadComposerSays {
            let says = await waitUntil(step.seconds ?? 10) { pane.composerLine == words }
            return (says, "the thread's composer says “\(pane.composerLine)”; “\(words)” wanted")
        }
        if let wanted = step.threadSessionsMenu {
            guard let button = pane.drawerHeaders[.terminal]?.sessions, !button.isHidden, await click(button) else {
                return (false, "the Terminal drawer's header shows no session")
            }
            guard await waitUntil(step.seconds ?? 5, { pane.sessionMenu?.isOpen == true }), let menu = pane.sessionMenu else { return (false, "the session menu did not open") }
            let rows = {
                menu.list.items.map { item in
                    [item.row.title.components(separatedBy: " · ").first ?? "", item.row.current == true ? "✓" : nil, item.row.detail].compactMap(\.self).joined(separator: " ")
                }
            }
            let says = await waitUntil(step.seconds ?? 5) { rows() == wanted }
            let said = rows()
            menu.close()
            return (says, "the session menu lists \(said); \(wanted) wanted")
        }
        if let text = step.threadTerminalPrints {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            let session = { pane.terminalShown?.session?.state.session }
            let attached = await waitUntil(step.seconds ?? 10) { session().map(door.attached) ?? false }
            guard attached, let name = session() else { return (false, "the thread's terminal \(session() ?? "has no session") never attached; the door holds \(door.sessions)") }
            door.print(name, text)
            let shown = await waitUntil(step.seconds ?? 10) { pane.terminalShown?.terminal.visibleText.contains(text) == true }
            return (shown, "\(name) printed \(text.debugDescription); the terminal shows \(pane.terminalShown?.terminal.visibleText.suffix(80).debugDescription ?? "nothing")")
        }
        if let wanted = step.threadKeys {
            guard await waitUntil(step.seconds ?? 10, { pane.terminalShown != nil }), let terminal = pane.terminalShown else {
                return (false, "the thread has no terminal, so \(wanted) would hold the keys by default")
            }
            let holder = { () -> String in
                if pane.composerHoldsKeys { return "composer" }
                guard let view = KeyHolder.of(self.shell.window.firstResponder) as? NSView, view.isDescendant(of: terminal) else { return "neither" }
                return "terminal"
            }
            let holds = await waitUntil(step.seconds ?? 5) { holder() == wanted }
            return (holds, "the keys are with the \(holder()); the \(wanted) wanted, first responder \(String(describing: shell.window.firstResponder))")
        }
        if let wanted = step.threadTerminalTyped {
            guard let door = GoldenDesk.door, let name = pane.terminalShown?.session?.state.session else { return (false, "the thread's terminal has no session on the runner's door") }
            let typed = { String(decoding: door.typed(into: name), as: UTF8.self) }
            let same = await waitUntil(step.seconds ?? 5) { typed() == wanted }
            return (same, "\(name) was typed \(typed().debugDescription); \(wanted.debugDescription) wanted")
        }
        if let wanted = step.threadDraftIs {
            guard case let .thread(id) = pane.showing else { return (false, "no thread is open: \(pane.showing)") }
            let draft = { pane.drafts[id] ?? "" }
            let holds = await waitUntil(step.seconds ?? 5) { draft() == wanted }
            return (holds, "the thread's draft is \(draft().debugDescription); \(wanted.debugDescription) wanted")
        }
        if let wanted = step.threadDraftHolds {
            guard case let .thread(id) = pane.showing else { return (false, "no thread is open: \(pane.showing)") }
            let draft = { pane.drafts[id] ?? "" }
            let holds = await waitUntil(step.seconds ?? 5) { draft().hasSuffix(wanted) }
            return (holds, "the thread's draft is \(draft().debugDescription); one ending \(wanted.debugDescription) wanted")
        }
        if let wanted = step.threadKeysIn {
            let holds = await waitUntil(step.seconds ?? 5) { pane.keysHeldBy == wanted }
            let said = { (holder: String) in holder == "neither" ? "neither" : "the \(holder)" }
            return (holds, "the keys are with \(said(pane.keysHeldBy)); \(said(wanted)) wanted, first responder \(String(describing: shell.window.firstResponder))")
        }
        if let wanted = step.threadToasts {
            let says = await waitUntil(step.seconds ?? 10) { wanted.allSatisfy { word in pane.filesToastsSaid.contains { $0.contains(word) } } }
            return (says, "the thread's Files' toasts say \(pane.filesToastsSaid); \(wanted) wanted among them")
        }
        if let text = step.threadTerminalShows {
            let shown = await waitUntil(step.seconds ?? 10) { pane.terminalShown?.terminal.visibleText.contains(text) == true && pane.terminalShown?.attaches == 1 }
            return (shown, "the terminal attached \(pane.terminalShown?.attaches ?? 0) times and shows \(pane.terminalShown?.terminal.visibleText.suffix(80).debugDescription ?? "nothing")")
        }
        return nil
    }
}
