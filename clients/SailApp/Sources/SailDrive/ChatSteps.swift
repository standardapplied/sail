import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook

/// The drive's chat server: a ``ChatDesk`` holding every chat the run opens, answering the chat
/// routes of the goldens' control plane and its reads; a chat step logs items into it.
final class DriveChats: Transport, Sendable {
    let desk: ChatDesk

    init() {
        desk = (try? ChatDesk(person: "uday", now: { Date() })) ?? DriveChats.unreadable()
    }

    private static func unreadable() -> ChatDesk {
        fatalError("the drive's ChatDesk cannot read its goldens")
    }

    /// Whether `request` is a chat's: opening one in a workspace, or a call or read of one; or,
    /// once a step had it list the person's sessions, the projects, harbor's workspaces or one's
    /// sessions, as the sessions run's sweep asks them.
    func serves(_ request: HTTPRequest) -> Bool {
        let path = request.path.split(separator: "?").first.map(String.init) ?? ""
        return path.hasPrefix("/v1/sessions/") || (request.method == .post && path.hasSuffix("/chats")) || (request.method == .get && desk.listsSessions && Self.listing(path))
    }

    private static func listing(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts == ["v1", "projects"] || parts.starts(with: ["v1", "projects", "harbor", "workspaces"]) && (parts.count == 4 || parts.count == 6 && parts[5] == "sessions")
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        try await desk.send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await desk.open(request)
    }
}

/// A chat item a step logs: its type and its fields, any JSON, in place of the server's own; a
/// call's detail, whole and unclipped, in place of the server's command.
struct ChatAppend: Decodable {
    var type: String
    var fields: [String: Given]?
    var detail: [String: String]?

    var logged: [String: any Sendable] {
        var logged = (fields ?? [:]).mapValues(\.value)
        if let detail { logged["detail"] = detail.reduce(into: ["clipped": false] as [String: any Sendable]) { $0[$1.key] = $1.value } }
        return logged
    }

    /// A field's value as the step's JSON gives it.
    enum Given: Decodable {
        case text(String), number(Double), flag(Bool), list([Given]), object([String: Given]), null

        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() {
                self = .null
            } else if let text = try? value.decode(String.self) {
                self = .text(text)
            } else if let flag = try? value.decode(Bool.self) {
                self = .flag(flag)
            } else if let number = try? value.decode(Double.self) {
                self = .number(number)
            } else if let list = try? value.decode([Given].self) {
                self = .list(list)
            } else {
                self = .object(try value.decode([String: Given].self))
            }
        }

        var value: any Sendable {
            switch self {
            case let .text(text): text
            case let .number(number): number
            case let .flag(flag): flag
            case let .list(list): list.map(\.value)
            case let .object(object): object.mapValues(\.value)
            case .null: NSNull()
            }
        }
    }
}

extension Driver {
    /// A chat's `count` messages just logged, timed to the last shown, then its conversation
    /// scrolled to its top and back by the wheel: said and kept as figures, judged by nothing.
    private func longChat(_ count: Int) async -> (Bool, String) {
        _ = mainStacks
        let last = "Message \(count) of a long conversation", began = CACurrentMediaTime()
        mainThread.reset()
        mainTurns.reset()
        guard await waitUntil(30, { self.shell.thisMac.chatWords.contains { $0.contains(last) } }) else { return (false, "\(last) was never shown") }
        let shown = (CACurrentMediaTime() - began) * 1000, shownTurn = mainTurns.longest, shownCPU = mainTurns.longestCPU
        tellHeld("taking \(count) messages")
        guard let scroll = shell.thisMac.chatScroll else { return (false, "no chat in front to scroll") }
        mainThread.reset()
        mainTurns.reset()
        let up = await flick(scroll, to: 0), down = await flick(scroll, to: 1)
        let scrollTurn = mainTurns.longest, scrollCPU = mainTurns.longestCPU
        tellHeld("scrolling \(count) messages")
        told("a chat of \(count) messages: logged to the last shown ms", shown)
        told("a chat of \(count) messages: the main thread's longest turn until shown ms", shownTurn)
        told("a chat of \(count) messages: the main thread's costliest turn until shown, CPU ms", shownCPU)
        told("a chat of \(count) messages scrolled end to end: the main thread's longest turn ms", scrollTurn)
        told("a chat of \(count) messages scrolled end to end: the main thread's costliest turn, CPU ms", scrollCPU)
        let said = String(format: "logged %d messages, the last shown %.1f ms after (the main thread's longest turn %.1f ms, its costliest %.1f ms of CPU); ", count, shown, shownTurn, shownCPU)
            + String(format: "scrolled end to end (%@; %@): its longest turn %.1f ms, its costliest %.1f ms of CPU", up.1, down.1, scrollTurn, scrollCPU)
        return (up.0 && down.0, said)
    }

    /// `count` pieces of an answer streamed into an open turn of `chat`, each logged once the one
    /// before is on the screen and timed from the chat server's log to the screen (to the drive's
    /// 10 ms look), the app's CPU over the stream; then a message carrying a file, timed to its
    /// chip: said and kept as figures, judged by nothing.
    private func streamedAnswer(_ count: Int, in chat: String) async -> (Bool, String) {
        let desk = GoldenDesk.chats.desk
        desk.turnOpen(chat, true)
        mainThread.reset()
        mainTurns.reset()
        let began = CACurrentMediaTime(), cpu = Self.cpuSeconds
        var waits: [Double] = []
        for index in 1 ... max(count, 1) {
            let piece = "p\(index)x", logged = CACurrentMediaTime()
            guard (try? desk.append("text", to: chat, ["text": index.isMultiple(of: 20) ? "\(piece).\n\n" : "\(piece) "])) != nil else { return (false, "the chat server logged no piece \(index)") }
            guard await waitUntil(10, { self.shell.thisMac.chatNewestWords.contains(piece) }) else { return (false, "piece \(index) was never shown") }
            waits.append((CACurrentMediaTime() - logged) * 1000)
        }
        let share = (Self.cpuSeconds - cpu) / (CACurrentMediaTime() - began) * 100, turn = mainTurns.longest, turnCPU = mainTurns.longestCPU
        tellHeld("streaming \(count) pieces")
        _ = try? desk.append("turn_ended", to: chat)
        let sorted = waits.sorted(), median = sorted[sorted.count / 2], p95 = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        let file = "/home/dev/.sail/drops/0190a1b2-0000-7000-8000-00000000000b/1-berths.pdf", sent = CACurrentMediaTime()
        guard (try? desk.append("message", to: chat, ["text": "Check the berths file", "attachments": [file]])) != nil else { return (false, "the chat server logged no message with a file") }
        guard await waitUntil(10, { self.shell.thisMac.chatNewestWords.contains("berths.pdf") }) else { return (false, "the file's chip was never shown: \(shell.thisMac.chatNewestWords)") }
        let chip = (CACurrentMediaTime() - sent) * 1000
        told("an answer streamed: a piece logged to shown, median ms", median)
        told("an answer streamed: a piece logged to shown, p95 ms", p95)
        told("an answer streamed: the app's CPU, % of one core", share)
        told("an answer streamed: the main thread's longest turn ms", turn)
        told("an answer streamed: the main thread's costliest turn, CPU ms", turnCPU)
        told("a message carrying a file: logged to its chip shown ms", chip)
        return (true, String(format: "streamed %d pieces: logged to shown median %.1f ms, p95 %.1f ms, longest %.1f ms; the app's CPU %.0f%% of a core; the main thread's longest turn %.1f ms (%.1f ms of CPU); a file's chip shown %.1f ms after its message was logged", count, median, p95, sorted.last ?? 0, share, turn, turnCPU, chip))
    }

    /// The app's CPU time so far, the drive's own included, in seconds.
    private static var cpuSeconds: Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    private func tellHeld(_ phase: String) {
        guard let gap = mainThread.stalls.longest() else { return }
        mainStacks.told(gap).forEach { print("chat, \(phase), the main thread's longest hold: \($0)") }
    }

    /// The chat steps, on the drive's chat server and the chat in front.
    func performChat(_ step: Step) async -> (Bool, String)? {
        let desk = GoldenDesk.chats.desk
        let newest = desk.chats.last ?? ""
        if let item = step.chatAppend {
            do {
                let seq = try desk.append(item.type, to: newest, item.logged)
                return (true, "logged \(item.type) at \(seq) in \(newest)")
            } catch {
                return (false, "the chat server logged no \(item.type): \(error)")
            }
        }
        if let count = step.chatMany {
            for index in 1 ... max(count, 1) {
                _ = try? desk.append("message", to: newest, ["text": "Message \(index) of a long conversation about the berths at pier 4."])
            }
            return await longChat(count)
        }
        if let count = step.chatStream {
            return await streamedAnswer(count, in: newest)
        }
        if let open = step.chatTurn {
            desk.turnOpen(newest, open)
            return (true, "a turn \(open ? "open" : "closed") in \(newest)")
        }
        if step.chatEnd == true {
            desk.end(newest)
            return (true, "ended \(newest)")
        }
        if step.chatRestart == true {
            desk.restart()
            return (true, "the chat server restarted")
        }
        if step.chatBoundPasses == true {
            desk.boundPasses()
            return (true, "every held read answered empty")
        }
        if step.chatSignOut == true {
            desk.signOut()
            return (true, "the chat server ended the sign-in")
        }
        if let words = step.chatSays {
            let unsaid = step.chatSaysNot ?? []
            let said = await waitUntil(step.seconds ?? 10) {
                let shown = self.shell.thisMac.chatWords
                return words.allSatisfy { word in shown.contains { $0.contains(word) } } && !unsaid.contains { word in shown.contains { $0.contains(word) } }
            }
            return (said, said ? "says \(words), none of \(unsaid)" : "says \(shell.thisMac.chatWords), not \(words) without \(unsaid)")
        }
        if let sentence = step.chatSelect, let name = step.chatSelectShot {
            var selections: [(Bool, String)] = []
            let (taken, said) = await inBothLooks(name) { file in
                selections.append(await self.selectSentence(sentence))
                await self.captureIfAsked(.window(self.shell.window.windowNumber), to: file)
            }
            return (taken && selections.allSatisfy(\.0), ([said] + selections.map(\.1)).joined(separator: " | "))
        }
        if step.chatScrollTop == true {
            return shell.thisMac.scrollChatToTop() ? (true, "scrolled to the top") : (false, "no chat in front")
        }
        if step.chatJump == true {
            guard let jump = shell.thisMac.chatJump else { return (false, "the chat in front shows no Jump to Latest") }
            let clicked = await click(jump)
            return (clicked, clicked ? "clicked Jump to Latest" : "could not click Jump to Latest")
        }
        if step.chatJumpOverChoice == true {
            guard let read = shell.thisMac.pointJump() else { return (false, "the chat in front shows no Jump to Latest over a choice") }
            return (!read.lit && read.jumpLit, "the pointer on Jump to Latest over \(read.choice): the choice \(read.lit ? "lit" : "dark"), the pill \(read.jumpLit ? "lit" : "dark")")
        }
        if step.chatDeliver == true {
            let seqs = desk.queued(in: newest)
            for seq in seqs {
                _ = try? desk.append("delivered", to: newest, ["message": seq])
            }
            return (!seqs.isEmpty, "delivered \(seqs) in \(newest)")
        }
        if let marks = step.tabMarks {
            let model = { self.shell.thisMac.model }
            let shown = { Set(model().tabs.map { "\(model().mark(of: $0.id))" }) }
            let all = await waitUntil(step.seconds ?? 10) { Set(marks).isSubset(of: shown()) }
            return (all, "the strip marks \(shown().sorted()), \(marks) wanted")
        }
        if let most = step.newTabsUntilACountDot {
            let strip = shell.thisMac.strip
            for _ in 0 ..< most where !strip.needsYouHidden {
                shell.thisMac.newTab(nil)
                strip.layoutSubtreeIfNeeded()
            }
            let shown = await waitUntil(step.seconds ?? 5) { strip.needsYouHidden && strip.count.attributedTitle.containsAttachments }
            // Each new chat reads its workspace's sign-in as it opens (`signInFirst`): the step ends
            // once those reads are answered and no more are asked, so no read of theirs is answered by
            // what a later step makes the control plane say.
            var last = await GoldenDesk.shared.traffic, still = 0
            let settled = await waitUntilAsync(10) {
                try? await Task.sleep(for: .milliseconds(100))
                let now = await GoldenDesk.shared.traffic
                still = now == last && now.asked == now.answered ? still + 1 : 0
                last = now
                return still >= 3
            }
            return (shown && settled, (shown ? "a dot on the count" : "no dot on the count after \(most) new tabs") + (settled ? "" : "; their reads never settled"))
        }
        if let signIn = await performSignIn(step) {
            return signIn
        }
        if let done = await performAnswers(step, desk) { return done }
        if let count = step.chatEnds {
            let ended = await waitUntil(step.seconds ?? 10) { desk.requests.filter { $0.path.hasSuffix(":end") }.count == count }
            return (ended, "\(desk.requests.filter { $0.path.hasSuffix(":end") }.count) ended, \(count) wanted")
        }
        return nil
    }

    /// The sign-in steps: the sheet read and pressed, the harness's sign-in on the drive's runner
    /// door printing, typed into and ending, the signed-out line's Sign In.
    private func performSignIn(_ step: Step) async -> (Bool, String)? {
        let sheet = { self.shell.thisMac.signInSheet }
        if let words = step.signInSays {
            let said = await waitUntil(step.seconds ?? 10) { words.allSatisfy { word in (sheet()?.words ?? []).contains { $0.contains(word) } } }
            return (said, "the sign-in sheet says \(sheet()?.words ?? []), not \(words)")
        }
        if let title = step.signInPress {
            guard let button = [sheet()?.cancel, sheet()?.primary].compactMap(\.self).first(where: { $0.title == title && $0.isEnabled }) else {
                return (false, "the sign-in sheet offers no \(title) to press")
            }
            button.sendAction(button.action, to: button.target)
            return (true, "pressed \(title)")
        }
        if let count = step.signInOpened {
            let opened = await waitUntil(step.seconds ?? 10) { self.signInPages.count == count }
            return (opened, "opened \(signInPages.map(\.absoluteString))")
        }
        if step.chatSignIn == true {
            return shell.thisMac.pressSignInOnTheLine() ? (true, "pressed the line's Sign In") : (false, "no signed-out line offers Sign In")
        }
        guard step.signInPrints != nil || step.signInEnds != nil || step.signInTyped != nil else { return nil }
        guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
        let own = { sheet()?.terminal.session?.state.session }
        let running = await waitUntil(step.seconds ?? 10) { own().map { door.signIns.contains($0) && door.attached($0) } ?? false }
        guard running, let session = own() else {
            return (false, "the sheet's own sign-in \(own() ?? "none") never ran attached on the runner, whose sign-ins are \(door.signIns)")
        }
        if let text = step.signInPrints {
            door.print(session, text.replacingOccurrences(of: "\n", with: "\r\n"))
            return (true, "\(session) printed \(text.count) characters")
        }
        if let reason = step.signInEnds {
            door.exit(session, saying: reason)
            return (true, "\(session) ended \(reason)")
        }
        let wanted = Array((step.signInTyped ?? "").utf8)
        let typed = await waitUntil(step.seconds ?? 10) { door.typed(into: session).suffix(wanted.count).elementsEqual(wanted) }
        if typed { door.print(session, step.signInTyped ?? "") }
        return (typed, "the sign-in was typed \(String(decoding: door.typed(into: session).suffix(80), as: UTF8.self).debugDescription)")
    }
}

extension Driver {
    /// The steps that answer what the agent asks, change the mode and list the skills, on the chat
    /// in front.
    private func performAnswers(_ step: Step, _ desk: ChatDesk) async -> (Bool, String)? {
        let bench = shell.thisMac
        if let title = step.chatPress {
            let found = { bench.cardControl(title) }
            guard await waitUntil(step.seconds ?? 10, { found() != nil }), let button = found() else { return (false, "no card offers \(title): \(shell.thisMac.chatWords)") }
            let before = whereKeysGo, point = bench.cardPoint(button)
            // As a person scrolls to what they press: the conversation may hold it out of its view
            // (a row opened above pushes it up), where a click would reach whatever is over it.
            button.scrollToVisible(NSRect(x: point.x, y: point.y, width: 1, height: 1).insetBy(dx: -Look.Space.s, dy: -Look.Space.s))
            let clicked = await clickWhenReached { (button, point) }
            let under = button.window?.contentView?.superview?.hitTest(clickPoint(point, in: button)).map { "\(type(of: $0))" } ?? "nothing"
            return (clicked, "\(clicked ? "clicked" : "could not reach, \(under) over it, nor click") \(title); before, \(before); after, \(whereKeysGo)")
        }
        if let body = step.chatPosted {
            func object(_ data: Data?) -> NSDictionary? {
                data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
            }
            let last = { desk.requests.last { $0.method != .get } }
            let posted = await waitUntil(step.seconds ?? 10) { object(last()?.body) == object(Data(body.utf8)) }
            return (posted, "\(last()?.route ?? "nothing") posted \(last()?.body.map { String(decoding: $0, as: UTF8.self) } ?? "nothing")")
        }
        if let label = step.chatMode ?? step.chatModel {
            let control = step.chatMode == nil ? bench.modelButton : bench.modeButton
            guard let picker = bench.chatPicker, await open(control), let row = picker.list.rows.first(where: { $0.content.title == label }) else {
                return (false, "the list offers no \(label): \(bench.chatPicker?.list.words ?? [])")
            }
            let clicked = await click(row)
            let shut = await waitUntil(2) { !picker.isOpen }
            return (clicked && shut && bench.chatHoldsKeys, "\(clicked ? "clicked" : "could not click") \(label); the list is \(shut ? "closed" : "open"); \(whereKeysGo)")
        }
        if let words = step.chatModelRefused {
            guard let last = bench.chatInFront?.last, let session = desk.chats.last, let seq = try? desk.append("refused", to: session, ["id": "model-\(last)", "words": words]) else {
                return (false, "no chat in front asked for a model")
            }
            return (true, "the harness refused the model asked at \(last), logged at \(seq)")
        }
        if let name = step.chatModelMenuShot ?? step.chatModelMenuRightToLeftShot {
            let rightToLeft = step.chatModelMenuShot == nil
            var whole: [Bool] = [], seen: [String] = []
            let (taken, said) = await inBothLooks(name) { file in
                if rightToLeft, let pane = bench.chatInFront?.pane {
                    Self.direct(pane, rightToLeft: true)
                    pane.layoutSubtreeIfNeeded()
                }
                guard let picker = bench.chatPicker, await self.open(bench.modelButton) else { return }
                await self.drawnAndCommitted()
                await self.captureIfAsked(.window(self.shell.window.windowNumber), to: file)
                let inside = self.shell.window.convertToScreen(self.shell.window.contentLayoutRect).contains(picker.popover.frame)
                let words = picker.list.words
                self.press("escape", [])
                whole.append(inside && !picker.isOpen && bench.chatHoldsKeys)
                seen.append("\(words) \(inside ? "inside" : "past") the window, then \(picker.isOpen ? "open" : "closed") with \(self.whereKeysGo)")
            }
            if rightToLeft, let pane = bench.chatInFront?.pane {
                Self.direct(pane, rightToLeft: false)
                pane.layoutSubtreeIfNeeded()
            }
            return (taken && whole == [true, true], said + "; " + seen.joined(separator: " | "))
        }
        if let dimmed = step.chatModeDimmed {
            let reached = await waitUntil(step.seconds ?? 10) { bench.modeButton?.isEnabled == !dimmed }
            return (reached, "the mode control is \(bench.modeButton?.isEnabled == true ? "offered" : "dimmed")")
        }
        if let name = step.chatModeMenuShot {
            var walked: [Bool] = [], seen: [String] = []
            let (taken, said) = await inBothLooks(name) { file in
                guard let picker = bench.chatPicker, await self.open(bench.modeButton) else { return }
                self.press("arrowDown", [])
                self.press("arrowDown", [])
                await self.drawnAndCommitted()
                await self.captureIfAsked(.window(self.shell.window.windowNumber), to: file)
                let list = picker.list, second = list.rows.count > 1 && list.highlighted == 1
                self.press("escape", [])
                walked.append(second && !picker.isOpen && bench.chatHoldsKeys)
                seen.append("\(list.highlighted.map { list.rows[$0].content.title } ?? "nothing") highlighted of \(list.words), then \(picker.isOpen ? "open" : "closed") with \(self.whereKeysGo)")
            }
            return (taken && walked == [true, true], said + "; " + seen.joined(separator: " | "))
        }
        if let name = step.chatSkillsScrolledShot {
            var walked: [Bool] = [], seen: [String] = []
            let (taken, said) = await inBothLooks(name) { file in
                guard let picker = bench.chatPicker, picker.isOpen else { return }
                let list = picker.list
                for _ in 1 ..< list.rows.count {
                    self.press("arrowDown", [])
                }
                await self.drawnAndCommitted()
                await self.captureIfAsked(.window(self.shell.window.windowNumber), to: file)
                let last = list.rows.count - 1, inSight = list.rows.last.map { list.scroll.documentVisibleRect.contains($0.frame) } == true
                let tall = Double(picker.popover.frame.height), tenRows = abs(tall - list.restingHeight - 2 * Popover.padding) < 0.5
                walked.append(list.highlighted == last && inSight && tenRows && bench.chatHoldsKeys)
                seen.append("row \(list.highlighted.map { "\($0)" } ?? "none") of \(list.rows.count) highlighted, \(inSight ? "in sight" : "out of sight"), the list \(Int(tall)) pt tall, \(tenRows ? "its ten rows whole" : "not its ten rows' height"), and scrolled \(Int(list.scroll.documentVisibleRect.minY)) pt; \(self.whereKeysGo)")
                self.press("arrowDown", [])
            }
            return (taken && walked == [true, true], said + "; " + seen.joined(separator: " | "))
        }
        if let words = step.chatDraft {
            let held = bench.setChatDraft(words)
            return (held, held ? "the composer holds “\(words)”" : "no chat in front")
        }
        if let words = step.chatBoxTakes {
            guard let box = bench.chatBoxWords else { return (false, "no chat in front shows an empty box") }
            let before = whereKeysGo
            guard await click(box) else { return (false, "the box could not be clicked") }
            let took = await waitUntil(step.seconds ?? 5) { bench.chatHoldsKeys }
            if took {
                for character in words {
                    key(character)
                    await Task.yield()
                }
            }
            let typed = await took ? waitUntil(step.seconds ?? 5) { bench.chatDraft == words } : false
            let said = "before the click, \(before); after it, \(whereKeysGo); the box holds “\(bench.chatDraft ?? "")”"
            return (bench.setChatDraft("") && typed, said)
        }
        return nil
    }

    /// The message that shows `sentence` selected from it to the message's end, as a person does:
    /// brought into sight, a click before its first letter, then Shift-End.
    fileprivate func selectSentence(_ sentence: String) async -> (Bool, String) {
        let views = shell.window.contentView.map { Self.views(in: $0) } ?? []
        guard let text = views.compactMap({ $0 as? NSTextView }).first(where: { !$0.isHiddenOrHasHiddenAncestor && $0.string.contains(sentence) }),
              let layout = text.layoutManager, let container = text.textContainer
        else { return (false, "no message shows “\(sentence)”") }
        let words = text.string as NSString, start = words.range(of: sentence).location
        text.scrollRangeToVisible(NSRange(location: start, length: sentence.utf16.count))
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: start, length: 1), actualCharacterRange: nil)
        let first = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        guard await click(text, at: NSPoint(x: first.minX + 1, y: first.midY)), let toTheEnd = Keys.named("end", modifiers: ["shift"])
        else { return (false, "could not click “\(sentence)”") }
        send(toTheEnd)
        let selected = text.selectedRange()
        let whole = selected == NSRange(location: start, length: words.length - start) && shell.window.firstResponder === text
        return (whole, "selected \(words.substring(with: selected).debugDescription) at \(selected), wanted from \(start); \(whereKeysGo)")
    }

    /// The chat in front's list opened by a real click on `control`, its mode control or its model
    /// control: true once it shows.
    private func open(_ control: NSButton?) async -> Bool {
        guard let button = control, let picker = shell.thisMac.chatPicker, await click(button) else { return false }
        return await waitUntil(2) { picker.isOpen && picker.anchor === button }
    }
}
