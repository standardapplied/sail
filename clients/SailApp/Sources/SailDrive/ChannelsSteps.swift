import AppKit
import Foundation
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailShell

extension Driver {
    /// The channels run's steps: the channels' stream written with recorded frames, and ended, as
    /// ``GoldenDesk`` serves it, and other routes answered by other recorded examples; what the
    /// Channels section says of its channels, its threads, its connection and the open thread; a
    /// thread chosen, a button of the thread and This Mac chosen by a click; and its columns at a size.
    func performChannels(_ step: Step) async -> (Bool, String)? {
        let view = shell.channels
        if let frames = step.streamFrames {
            guard let bytes = try? frames.map({ try $0.bytes() }) else { return (false, "a frame of \(frames.map(\.name)) is not recorded") }
            let written = await waitUntilAsync(step.seconds ?? 10) { await GoldenDesk.shared.write(bytes) }
            return (written, written ? "wrote \(frames.map(\.name).joined(separator: ", "))" : "no channels' stream was open to write \(frames.map(\.name))")
        }
        if step.streamEnds == true {
            await GoldenDesk.shared.endStream()
            return (true, "the channels' stream ended")
        }
        if let names = step.channelsSidebar {
            let said = { view.sidebar.rows.map { $0.row.unconfirmed ? "\($0.row.name), not confirmed" : $0.row.pending ? "\($0.row.name), creating" : $0.row.unread ? "\($0.row.name), unread" : $0.row.name } }
            let says = await waitUntil(step.seconds ?? 10) { said() == names }
            return (says, "the sidebar says \(said()), chosen \(view.sidebar.list.chosen ?? "none"); \(names) wanted")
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
            let list = view.sidebar.list
            let id = { view.sidebar.rows.first { $0.row.name == name }?.id }
            guard await waitUntil(step.seconds ?? 10, { id() != nil }), let row = id(), await clickRow(row, in: list) else { return (false, "no channel row says \(name): \(view.sidebar.rows.map(\.row.name))") }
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
        if step.chooseThisMac == true {
            guard await clickRow(ChannelsSidebar.thisMac, in: view.sidebar.list) else { return (false, "This Mac's row could not be clicked") }
            let shown = await waitUntil(step.seconds ?? 5) { self.shell.rail.selected == .sessions && view.isHidden }
            return (shown, "the rail shows \(shell.rail.selected?.rawValue ?? "nothing"); the sidebar's chosen row is \(view.sidebar.list.chosen ?? "none")")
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
        if let done = await performNewChannel(step) { return done }
        if let done = await performAddPeople(step) { return done }
        if step.channelsFit == true {
            view.layoutSubtreeIfNeeded()
            let fault = channelsFault(view)
            return (fault == nil, fault ?? "the sidebar \(view.sidebar.frame), the threads \(view.threads.frame) and the room after them fit \(view.bounds)")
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
            guard await waitUntil(step.seconds ?? 10, { more() != nil }), let button = more() else { return (false, "the column \(name) shows no Show More: \(board.said)") }
            return (await click(button), "clicked Show More in \(name)")
        }
        if let asked = step.cardMenu, asked.count == 3 {
            return await openCardMenu(on: asked[0], by: asked[1], choosing: asked[2], within: step.seconds ?? 10)
        }
        if let words = step.threadChip {
            let said = { view.pane.header?.task?.title ?? "" }
            let says = await waitUntil(step.seconds ?? 10) { said() == words }
            return (says, "the thread's chip says “\(said())”; “\(words)” wanted")
        }
        return nil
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
            guard let window = tile.window, let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: clickPoint(NSPoint(x: tile.card.bounds.midX, y: tile.card.bounds.midY), in: tile.card), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else {
                tracked.abandon()
                return (false, "no right-click could be made on \(title)")
            }
            NSApp.postEvent(event, atStart: false)
        default:
            tracked.abandon()
            return (false, "no way \(way) to open a menu")
        }
        let chose = await tracked.chosen(within: seconds, by: self)
        Hover.put(over: tile, false)
        return (chose, chose ? "chose \(item) from \(title)'s menu, opened by \(way)" : "the \(way) on \(title) opened no menu")
    }

    /// New Channel's steps: its name typed as a person types it, a button of it clicked, and what it says read as facts.
    private func performNewChannel(_ step: Step) async -> (Bool, String)? {
        let asking = { self.shell.channels.newChannel.flatMap { $0.sheet.window.sheetParent == nil ? nil : $0 } }
        if let name = step.newChannelType {
            guard let up = asking(), let field = up.sheet.field?.field, await click(field) else { return (false, "no New Channel to type into") }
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
                return (false, "New Channel shows no \(title)")
            }
            return (true, "clicked \(title)")
        }
        if let wanted = step.newChannelIs {
            let facts = { asking().map(Self.facts) ?? ["closed"] }
            let found = await waitUntil(step.seconds ?? 5) { Set(wanted).isSubset(of: facts()) }
            return (found, "New Channel: " + facts().joined(separator: ", "))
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
            guard let up = asking(), let field = up.sheet.field?.field, await click(field) else { return (false, "no Add People to type into") }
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
                return (false, "Add People shows no \(title)")
            }
            return (true, "clicked \(title)")
        }
        if let wanted = step.addPeopleIs {
            let facts = { asking().map(Self.facts) ?? ["closed"] }
            let found = await waitUntil(step.seconds ?? 5) { Set(wanted).isSubset(of: facts()) }
            return (found, "Add People: " + facts().joined(separator: ", "))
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
            if how == "removed" { header.removeFromSuperview() } else { shell.select(.workspaces) }
            let closed = await waitUntil(step.seconds ?? 5) { !header.members.picker.isOpen }
            if how == "removed" {
                place?.addSubview(header, positioned: below == nil ? .below : .above, relativeTo: below)
            } else {
                shell.select(.channels)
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
        let sidebar = view.sidebar.frame, threads = view.threads.frame, bounds = view.bounds
        guard Double(threads.width) >= ChannelsView.threadsWidth.least - 0.5 else { return "the threads are \(threads.width) pt wide, under their least" }
        guard Double(view.pane.frame.width) >= ThreadPane.least - 0.5, bounds.contains(view.pane.frame) else { return "the thread \(view.pane.frame) is under its least or past \(bounds)" }
        guard bounds.contains(sidebar), bounds.contains(threads), sidebar.intersection(threads).width < 0.5 else {
            return "the sidebar \(sidebar) and the threads \(threads) do not stand side by side in \(bounds)"
        }
        guard let header = view.header else { return nil }
        let controls = ([header.members.button as NSView, header.newThread] + [header.parts].compactMap(\.self)).map { $0.convert($0.bounds, to: header) }
        guard controls.allSatisfy({ header.bounds.insetBy(dx: -0.5, dy: -0.5).contains($0) }) else { return "the header's controls \(controls) leave its bar \(header.bounds)" }
        return nil
    }
}

extension Step {
    /// A recorded frame of the channels' stream, `stream-<name>.json`, its `id` and the `event` of
    /// the message it carries given anew, that message's `seq`, and any of its object's fields, where
    /// these are set; an agent's words frame its `index` and `text`.
    struct StreamFrame: Decodable {
        var name: String
        var id: Int?
        var seq: Int?
        /// Fields of the object it carries given anew, as another channel's added.
        var object: [String: String]?
        /// Numbers of the object it carries given anew, as a channel read's `read_up_to`.
        var numbers: [String: Int]?
        var index: Int?
        var text: String?

        func bytes() throws -> [UInt8] {
            try Wire.frame(name, id: id) { data in
                if let index { data["index"] = index }
                if let text { data["text"] = text }
                guard var object = data["object"] as? [String: Any] else { return }
                if let id, object["event"] != nil { object["event"] = id }
                if let seq { object["seq"] = seq }
                for (key, value) in self.object ?? [:] { object[key] = value }
                for (key, value) in numbers ?? [:] { object[key] = value }
                data["object"] = object
            }
        }
    }
}

extension Driver {
    /// The steps on the open thread's Terminal and Files: a part chosen, what the pane says in its place, and the terminal attached
    /// to its session on the runner's door and what it shows.
    func performThreadComputer(_ step: Step) async -> (Bool, String)? {
        let pane = shell.channels.pane
        if let named = step.threadPart {
            guard let part = ThreadPart.allCases.first(where: { "\($0)" == named }) else { return (false, "no part \(named)") }
            let chosen = await waitUntil(step.seconds ?? 10) { pane.choose(part: part) }
            return (chosen, "the thread shows its \(pane.part)")
        }
        if let words = step.threadStated {
            let says = await waitUntil(step.seconds ?? 10) { (pane.stated ?? "") == words }
            return (says, "the thread says \(pane.stated.map { "“\($0)”" } ?? "nothing") in place of its part")
        }
        if let words = step.threadComposerSays {
            let says = await waitUntil(step.seconds ?? 10) { pane.composerLine == words }
            return (says, "the thread's composer says “\(pane.composerLine)”; “\(words)” wanted")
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
            guard let terminal = pane.terminalShown else { return (false, "the thread has no terminal, so \(wanted) would hold the keys by default") }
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
        if let text = step.threadTerminalShows {
            let shown = await waitUntil(step.seconds ?? 10) { pane.terminalShown?.terminal.visibleText.contains(text) == true && pane.terminalShown?.attaches == 1 }
            return (shown, "the terminal attached \(pane.terminalShown?.attaches ?? 0) times and shows \(pane.terminalShown?.terminal.visibleText.suffix(80).debugDescription ?? "nothing")")
        }
        return nil
    }
}
