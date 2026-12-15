import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailShell

extension Driver {
    /// The channels run's steps: the channels' stream written with recorded frames, and ended, as
    /// ``GoldenDesk`` serves it, and other routes answered by other recorded examples; what the
    /// Channels section says of its channels, its threads, its connection and the open thread; a
    /// thread chosen and a button of the thread clicked; and its columns at a size.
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
            let said = { view.homePanel.rows.map { $0.row.unconfirmed ? "\($0.row.name), not confirmed" : $0.row.pending ? "\($0.row.name), creating" : $0.row.unread ? "\($0.row.name), unread" : $0.row.name } }
            let says = await waitUntil(step.seconds ?? 10) { said() == names }
            return (says, "the sidebar says \(said()), chosen \(view.homePanel.list.chosen ?? "none"); \(names) wanted")
        }
        if let rows = step.threadsSay {
            let says = await waitUntil(step.seconds ?? 10) { view.threads.said == rows }
            return (says, "the threads say \(view.threads.said); \(rows) wanted")
        }
        if let word = step.channelHeaderSays {
            let said = { view.header.map { $0.connection.said ?? "" } }
            let says = await waitUntil(step.seconds ?? 10) { said() == word }
            return (says, "the header says \(said().map { "“\($0)”" } ?? "nothing, as there is none"); “\(word)” wanted")
        }
        if let title = step.chooseThread {
            let list = view.threads.list
            let id = { list.entries.lazy.compactMap { entry -> String? in if case let .item(item) = entry, item.name == title { item.id } else { nil } }.first }
            guard await waitUntil(step.seconds ?? 10, { id() != nil }), let row = id(), await clickRow(row, in: list) else { return (false, "no thread row says \(title): \(view.threads.said)") }
            return (true, "clicked \(title); chosen \(list.chosen ?? "none")")
        }
        if let name = step.chooseChannel {
            if view.sidePanel !== view.homePanel, let home = shell.rail.button(.home) {
                guard await click(home), await waitUntil(step.seconds ?? 5, { view.sidePanel === view.homePanel && !view.homePanel.isHidden }) else {
                    return (false, "Home on the rail could not be clicked to show its channels")
                }
            }
            let list = view.homePanel.list
            let id = { view.homePanel.rows.first { $0.row.name == name }?.id }
            guard await waitUntil(step.seconds ?? 10, { id() != nil }), let row = id(), await clickRow(row, in: list) else { return (false, "no channel row says \(name): \(view.homePanel.rows.map(\.row.name))") }
            let chosen = await waitUntil(step.seconds ?? 5) { view.chosen == row }
            return (chosen, "clicked \(name); the section shows \(view.chosen ?? "no channel")")
        }
        if let id = step.channelEmpty {
            do {
                try await GoldenDesk.shared.answerEmptyChannel(id)
                return (true, "channel \(id) holds no thread from now on")
            } catch {
                return (false, "the recorded pages: \(error)")
            }
        }
        if let title = step.hoverThread {
            let list = view.threads.list
            let id = list.entries.lazy.compactMap { entry -> String? in if case let .item(item) = entry, item.name == title { item.id } else { nil } }.first
            guard title.isEmpty || id != nil else { return (false, "no thread row says \(title)") }
            list.point(at: id)
            return (true, title.isEmpty ? "the pointer given back" : "the pointer over \(title)")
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
        if let done = await performBoard(step) { return done }
        if let done = await performInbox(step) { return done }
        if let done = await performEnvironment(step) { return done }
        if let done = await performNewChannel(step) { return done }
        if let done = await performAddPeople(step) { return done }
        if step.channelsFit == true {
            view.layoutSubtreeIfNeeded()
            let fault = channelsFault(view)
            return (fault == nil, fault ?? "the sidebar \(view.homePanel.frame), the threads \(view.threads.frame) and the room after them fit \(view.bounds)")
        }
        return nil
    }

    /// The thread pane's steps: a route answered by another recorded example, what the pane says, a button of it clicked, its composer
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
            let point = NSPoint(x: target.bounds.midX, y: target.bounds.midY)
            return (await click(target, at: point), "clicked \(title) in the thread")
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
        if step.threadFocus == true {
            let took = await waitUntil(step.seconds ?? 5) { view.pane.focusComposer() }
            return (took, took ? "the composer has the keys" : "the composer could not take the keys: \(view.pane.showing)")
        }
        return nil
    }

    /// The board's steps: the channel's view chosen on its header's switch, what the board says, what a card's menu offers and an
    /// item of it chosen as a click on it chooses it, a button under a card clicked, a card clicked, and the open thread's task chip.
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
            return (await click(target), "clicked \(words) under \(title)")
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
            return (await click(button), "clicked Show more in \(name)")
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
            let offered = { view.pane.actions.more.menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? [] }
            let same = await waitUntil(step.seconds ?? 10) { offered() == wanted }
            return (same, "the thread's ⋯ offers \(offered()); \(wanted) wanted")
        }
        if let item = step.threadMenu {
            return await openThreadMenu(choosing: item, within: step.seconds ?? 10)
        }
        return nil
    }

    /// The open thread's ⋯ in the band opened by a real click on it, and its item `item` chosen once the menu itself says AppKit
    /// tracks it (``MenuTracked``), every menu then ended (``MenuBalance/even``).
    private func openThreadMenu(choosing item: String, within seconds: Double) async -> (Bool, String) {
        let actions = shell.channels.pane.actions
        shell.band.layoutSubtreeIfNeeded()
        let more = { actions.more.isHiddenOrHasHiddenAncestor || actions.more.menu?.items.contains(where: { $0.title == item }) != true ? nil : actions.more }
        guard await waitUntil(seconds, { more() != nil }), let button = more() else {
            return (false, "the thread's ⋯ offers no \(item): \(actions.more.menu?.items.map(\.title) ?? [])")
        }
        let tracked = MenuTracked(titled: item)
        guard await click(button) else {
            tracked.abandon()
            return (false, "the thread's ⋯ could not be clicked")
        }
        guard await tracked.chosen(within: seconds, by: self) else { return (false, "the click on the thread's ⋯ opened no menu; \(MenuBalance.shared.said)") }
        guard MenuBalance.shared.even else { return (false, "chose \(item) from the thread's ⋯, but a menu is left tracking: \(MenuBalance.shared.said)") }
        return (true, "chose \(item) from the thread's ⋯")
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

    /// The inbox's steps: the count its row in the sidebar says, that row clicked, what the inbox says, a row's menu opened as a
    /// person opens it and an item of it chosen, what a row offers, a row clicked, whether the store holds the inbox; and what holds
    /// the keys in the section and the thread open there.
    private func performInbox(_ step: Step) async -> (Bool, String)? {
        let view = shell.channels, list = view.inbox.inbox.list
        let row = { (title: String) in
            list.entries.lazy.compactMap { entry -> String? in if case let .item(item) = entry, item.name == title { item.id } else { nil } }.first
        }
        if let count = step.inboxRail {
            let said = { self.shell.rail.button(.inbox).map { button in button.count.map { $0 > 0 ? "\($0)" : "" } ?? "" } }
            let says = await waitUntil(step.seconds ?? 10) { said() == count }
            return (says, "the rail's Inbox says \(said().map { "“\($0)”" } ?? "nothing, as it is not offered"); “\(count)” wanted")
        }
        if step.chooseInbox == true {
            guard await waitUntil(step.seconds ?? 10, { self.shell.rail.button(.inbox) != nil }), let inbox = shell.rail.button(.inbox), await click(inbox) else {
                return (false, "the rail's Inbox could not be clicked")
            }
            let shown = await waitUntil(step.seconds ?? 5) { view.inboxChosen && !view.inbox.isHidden }
            return (shown, "the section shows \(view.inboxChosen ? "the inbox" : view.chosen ?? "no channel")")
        }
        if let rows = step.inboxSays {
            let says = await waitUntil(step.seconds ?? 10) { view.inbox.inbox.said == rows }
            return (says, "the inbox says \(view.inbox.inbox.said); \(rows) wanted")
        }
        if let asked = step.inboxMenu, asked.count == 3 {
            return await openInboxMenu(on: asked[0], by: asked[1], choosing: asked[2], within: step.seconds ?? 10)
        }
        if let wanted = step.inboxOffers, let title = wanted.first {
            let offered = {
                list.entries.lazy.compactMap { entry -> [String]? in if case let .item(item) = entry, item.name == title { item.actions.map(\.title) } else { nil } }.first
            }
            let same = await waitUntil(step.seconds ?? 10) { offered() == Array(wanted.dropFirst()) }
            return (same, "\(title) offers \(offered().map { "\($0)" } ?? "nothing, as no inbox row says it"); \(wanted.dropFirst()) wanted")
        }
        if let title = step.chooseInboxItem {
            view.layoutSubtreeIfNeeded()
            guard await waitUntil(step.seconds ?? 10, { row(title) != nil }), let id = row(title), await clickRow(id, in: list) else {
                return (false, "no inbox row says \(title): \(view.inbox.inbox.said)")
            }
            let left = await waitUntil(step.seconds ?? 5) { !view.inboxChosen && !view.pane.isHidden }
            return (left, "clicked \(title); the section shows \(view.inboxChosen ? "the inbox" : view.chosen ?? "no channel")")
        }
        if let held = step.inboxHeld {
            let holds = await waitUntil(step.seconds ?? 5) { (self.shell.sessions?.inbox != nil) == held }
            return (holds, "the store \(shell.sessions?.inbox == nil ? "holds no" : "holds the") inbox")
        }
        if let wanted = step.channelsKeys {
            let holder = { () -> String in
                let held = KeyHolder.of(self.shell.window.firstResponder)
                if held === view.threads.list { return "threads" }
                if held === list { return "inbox" }
                if held === view.homePanel.list { return "sidebar" }
                return "neither"
            }
            let holds = await waitUntil(step.seconds ?? 5) { holder() == wanted }
            return (holds, "the keys are with the \(holder()); the \(wanted) wanted, first responder \(String(describing: shell.window.firstResponder))")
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

    /// The menu of the inbox's row titled `title` opened by a real click on its ⋯, the pointer put over the row and its actions
    /// shown first and the ⋯ found again as the app takes the click, as every row's ⋯ is clicked
    /// (``click(modifiers:count:on:meanwhile:)``), or by a right-click on the row, and its item `item` chosen as a person chooses
    /// it (``MenuTracked``), every menu then ended (``MenuBalance/even``); one that opened no menu says what a click on the ⋯ reached
    /// and which menus did open.
    private func openInboxMenu(on title: String, by way: String, choosing item: String, within seconds: Double) async -> (Bool, String) {
        let inbox = shell.channels.inbox.inbox, list = inbox.list
        shell.channels.layoutSubtreeIfNeeded()
        let id = { list.entries.lazy.compactMap { entry -> String? in if case let .item(row) = entry, row.name == title { row.id } else { nil } }.first }
        guard await waitUntil(seconds, { id() != nil }), let row = id() else { return (false, "no inbox row says \(title): \(inbox.said)") }
        let tracked = MenuTracked(titled: item), seen = MenusSeen()
        defer { seen.stop() }
        let more = { Self.more(row, holding: item, in: list) }
        switch way {
        case "ellipsis":
            list.point(at: row)
            guard await waitUntil(seconds, { list.actionsShown(row) && more() != nil }) else {
                tracked.abandon()
                list.point(at: nil)
                return (false, "\(title)'s actions did not show under the pointer")
            }
            guard await click(on: { more().map { ($0, NSPoint(x: $0.bounds.midX, y: $0.bounds.midY)) } }) else {
                tracked.abandon()
                list.point(at: nil)
                return (false, "\(title)'s ⋯ could not be clicked")
            }
        case "right-click":
            guard let index = list.entries.firstIndex(where: { if case let .item(entry) = $0 { entry.id == row } else { false } }) else {
                tracked.abandon()
                return (false, "no right-click could be made on \(title)")
            }
            let rect = list.rect(ofRow: index)
            guard rightClick(NSPoint(x: rect.midX, y: rect.midY), in: list) else {
                tracked.abandon()
                return (false, "no right-click could be made on \(title)")
            }
        default:
            tracked.abandon()
            return (false, "no way \(way) to open a menu")
        }
        let chose = await tracked.chosen(within: seconds, by: self)
        let hit = more().flatMap { button in
            list.window.map { window in Hover.hit(in: window, at: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)) }
        }.map { view in view.map { "\(type(of: $0))\($0 === more() ? ", its ⋯" : "")" } ?? "nothing" } ?? "no ⋯ to test"
        let facts = "its actions \(list.actionsShown(row) ? "shown" : "not shown"), a click on its ⋯ reaching \(hit), menus that began tracking: \(seen.titles), \(MenuBalance.shared.said)"
        list.point(at: nil)
        guard chose else { return (false, "the \(way) on \(title) opened no menu; \(facts)") }
        guard MenuBalance.shared.even else { return (false, "chose \(item) from \(title)'s menu, but a menu is left tracking: \(MenuBalance.shared.said)") }
        return (true, "chose \(item) from \(title)'s menu, opened by \(way)")
    }

    /// New Channel's steps: its name typed as a person types it, a button of it clicked, and what it says read as facts.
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
            guard let up = asking(), let button = [up.sheet.confirm, up.sheet.cancel].first(where: { $0.title == title }), await click(button) else {
                return (false, "New channel shows no \(title)")
            }
            return (true, "clicked \(title)")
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

    /// Add People's steps: opened from the members' list by clicks, its filter typed as a person types it, a button of it clicked,
    /// what it says read as facts, and the members' count on their button.
    private func performAddPeople(_ step: Step) async -> (Bool, String)? {
        let view = shell.channels
        let asking = { view.addPeople.flatMap { $0.sheet.window.sheetParent == nil ? nil : $0 } }
        if step.addPeopleOpen == true {
            guard let members = view.header?.members, await click(members.button), await waitUntil(step.seconds ?? 5, { members.picker.isOpen }) else {
                return (false, "the members' list did not open")
            }
            guard let row = members.picker.list.rows.last, row.content.title == ChannelWords.addPeople, await click(row) else {
                return (false, "the members' list offers no \(ChannelWords.addPeople): \(members.picker.list.words)")
            }
            let up = await waitUntil(step.seconds ?? 5) { asking() != nil && !members.picker.isOpen }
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
            guard let up = asking(), let button = ([up.sheet.confirm, up.sheet.cancel] + (up.people.state?.actions ?? [])).first(where: { $0.title == title }), await click(button) else {
                return (false, "Add people shows no \(title)")
            }
            return (true, "clicked \(title)")
        }
        if let wanted = step.addPeopleIs {
            let facts = { asking().map(Self.facts) ?? ["closed"] }
            let found = await waitUntil(step.seconds ?? 5) { Set(wanted).isSubset(of: facts()) }
            return (found, "Add people: " + facts().joined(separator: ", "))
        }
        if let count = step.membersSay {
            let said = { view.header?.members.button.title }
            let says = await waitUntil(step.seconds ?? 10) { said() == count }
            return (says, "the members' button says \(said() ?? "nothing, as there is no header"); \(count) wanted")
        }
        if let how = step.membersListLetGo {
            guard let header = view.header, await click(header.members.button), await waitUntil(step.seconds ?? 5, { header.members.picker.isOpen }) else {
                return (false, "the members' list did not open")
            }
            let place = header.superview, siblings = place?.subviews ?? [], below = siblings.firstIndex(of: header).flatMap { $0 > 0 ? siblings[$0 - 1] : nil }
            if how == "removed" { header.removeFromSuperview() } else { shell.show(.account) }
            let closed = await waitUntil(step.seconds ?? 5) { !header.members.picker.isOpen }
            if how == "removed" {
                place?.addSubview(header, positioned: below == nil ? .below : .above, relativeTo: below)
            } else {
                shell.showWork()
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

    /// What does not fit in the Channels section now: the threads or the thread under their least
    /// width, a column past the section's edge or over another, or the header's controls outside its
    /// bar.
    private func channelsFault(_ view: ChannelsView) -> String? {
        let sidebar = view.homePanel.frame, threads = view.threads.frame, bounds = view.bounds
        guard Double(threads.width) >= ChannelsView.threadsWidth.least - 0.5 else { return "the threads are \(threads.width) pt wide, under their least" }
        if view.tucked {
            let edge = view.userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.maxX - threads.maxX) : Double(threads.minX)
            guard view.homePanel.isHidden, abs(edge) < 0.5 else { return "the sidebar put away left the threads \(threads) \(edge) pt from the sheet's leading edge" }
        }
        guard Double(view.pane.frame.width) >= ThreadPane.least - 0.5, bounds.contains(view.pane.frame) else { return "the thread \(view.pane.frame) is under its least or past \(bounds)" }
        guard view.tucked || bounds.contains(sidebar), bounds.contains(threads), sidebar.intersection(threads).width < 0.5 else {
            return "the sidebar \(sidebar) and the threads \(threads) do not stand side by side in \(bounds)"
        }
        guard let header = view.header else { return nil }
        let controls = ([header.members.button as NSView] + [header.parts].compactMap(\.self)).map { $0.convert($0.bounds, to: header) }
        guard controls.allSatisfy({ header.bounds.insetBy(dx: -0.5, dy: -0.5).contains($0) }) else { return "the header's controls \(controls) leave its bar \(header.bounds)" }
        return nil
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

/// The first item of every menu that begins tracking while it watches, in order: what a step that waited for one menu opened
/// instead, or that none opened.
@MainActor
final class MenusSeen: NSObject {
    private(set) var titles: [String] = []

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(began(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func began(_ note: Notification) {
        titles.append((note.object as? NSMenu)?.items.first?.title ?? "an empty menu")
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
        (pane.header?.controls ?? []).filter { !$0.isHidden }.map { button in
            "\(button.title) \(button.isEnabled ? "on" : "off")" + (button.held ? " held" : "") + (button.why.map { ": \($0)" } ?? "")
        }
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
    /// (`threadOpens`), or brought into sight by one where it does not show (`threadTab`), and closed by a click on its header's
    /// Close or Back, and how the drawers stand then; the band's buttons as they stand; the window made wide enough for a drawer to
    /// stand beside the conversation; what the newest drawer says in its place, and the terminal attached to its session on the
    /// runner's door and what it shows.
    func performThreadComputer(_ step: Step) async -> (Bool, String)? {
        let pane = shell.channels.pane
        let named = step.threadOpens ?? step.threadTab
        if let named {
            guard let part = ThreadPart.allCases.first(where: { "\($0)" == named }), part != .conversation else { return (false, "no drawer \(named)") }
            if step.threadTab != nil, pane.shows(part) { return (true, "\(part.said) shows already; the drawers are \(Self.side(pane))") }
            shell.band.layoutSubtreeIfNeeded()
            let button = { part == .files ? pane.actions.files : pane.actions.terminal }
            guard await waitUntil(step.seconds ?? 10, { !button().isHiddenOrHasHiddenAncestor && button().isEnabled }) else {
                return (false, "the band offers no \(part.said) to click: \(Self.buttons(pane))")
            }
            let was = Self.side(pane)
            guard await click(button()) else { return (false, "the thread's \(part.said) could not be clicked") }
            let moved = await waitUntil(step.seconds ?? 5) { Self.side(pane) != was }
            return (moved, "clicked \(part.said) in the band; the drawers are \(Self.side(pane))")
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
            guard await click(button) else { return (false, "the drawer's \(way) could not be clicked") }
            let closed = await waitUntil(step.seconds ?? 5) { Self.side(pane) != was }
            return (closed, "clicked \(way); the drawers are \(Self.side(pane))")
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
            let view = shell.channels, frame = shell.window.frame, sidebar = view.homePanel.chosenWidth
            let beside = ThreadDrawers.wants([.terminal])[0], needs = sidebar + ChannelsView.threadsWidth.least + beside, chrome = Double(frame.width) - Double(view.bounds.width)
            let left = shell.window.screen?.visibleFrame.minX ?? frame.minX
            shell.window.setFrame(NSRect(x: left, y: frame.minY, width: needs + chrome, height: frame.height), display: true)
            view.layoutSubtreeIfNeeded()
            let card = Double(view.bounds.width), laid = ChannelsView.columns(card, sidebar: sidebar, threads: view.threadsChosen, wants: [beside])
            return (laid.rest >= beside, "the window is \(shell.window.frame.width) wide and the section \(card); with Terminal open the threads would be \(laid.threads) and the thread \(laid.rest), \(beside) wanted for it to stand beside the conversation, so the section needs \(needs) with the sidebar at \(sidebar); the screen leaves \(shell.window.screen.map { "\($0.visibleFrame)" } ?? "nothing, the window on none")")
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
            let stated = { pane.stated ?? pane.front.flatMap { pane.said(in: $0)?.title.stringValue } }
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
        if let wanted = step.threadDraftHolds {
            guard case let .thread(id) = pane.showing else { return (false, "no thread is open: \(pane.showing)") }
            let draft = { pane.drafts[id] ?? "" }
            let holds = await waitUntil(step.seconds ?? 5) { draft().hasSuffix(wanted) }
            return (holds, "the thread's draft is \(draft().debugDescription); one ending \(wanted.debugDescription) wanted")
        }
        if let wanted = step.threadKeysIn {
            let holds = await waitUntil(step.seconds ?? 5) { pane.keysHeldBy == wanted }
            return (holds, "the keys are with the \(pane.keysHeldBy); the \(wanted) wanted, first responder \(String(describing: shell.window.firstResponder))")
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
