import Foundation
import SailAPI
import SailChat
import SailDesign
import SailKitTestSupport
import SailPhoneShell
import SailTouch
import SailWorkbench
import UIKit

/// The phone's drive: the app's own shell in the simulator, against the kit's recorded control
/// plane and a scripted passkey. Each step acts as a person does (a tap is the window's own hit
/// test at the control's centre, then the control's action; typing is the field's own edit), checks
/// what the screen says, and leaves the frame in the look the simulator is in. It prints a line a
/// step and the count.
@MainActor
final class Drive {
    static let passkey = ScriptedPasskey()
    static let phone = Device.iPhone(.faceID)

    private let window: UIWindow
    private var shell: PhoneShell
    private var steps = 0, failed = 0
    private let frames: URL

    init(_ window: UIWindow) {
        self.window = window
        shell = Self.made
        frames = URL.documentsDirectory.appending(path: "frames")
    }

    private static var made: PhoneShell!
    /// What the shell made last keeps its session and its memory in.
    private static var vault = MemoryVault(), defaults = UserDefaults.standard
    /// The chat server the shell made last reads its chats from.
    private static var chats: ChatDesk!

    /// The shell a launch starts with: no one signed in, nothing remembered.
    static func shell(_ window: UIWindow) throws -> PhoneShell {
        UIView.setAnimationsEnabled(false)
        made = try fresh(window)
        return made
    }

    /// A shell on `window` that holds a session when `signedIn`, on a device that remembers nothing
    /// unless it is `again` the device of the shell before.
    static func fresh(_ window: UIWindow, signedIn: Bool = false, again: Bool = false) throws -> PhoneShell {
        let name = "sail.drive.\(UUID().uuidString)"
        guard let defaults = again ? defaults : UserDefaults(suiteName: name) else { throw LookError.missing("no defaults named \(name)") }
        let vault = MemoryVault(), plane = try ControlPlane(address: Planes.good)
        (Self.vault, Self.defaults) = (vault, defaults)
        if signedIn {
            _ = vault.holding(PasskeySession(sessionToken: "sess_golden14", fde: "uday", expiresAt: .distantFuture), at: plane)
            SignInMemory(defaults).reached(plane)
        }
        passkey.fail(nil)
        chats = try Planes.chats()
        let account = Account(authenticator: passkey, vault: vault, on: phone, connect: try Planes.connect(chats: chats))
        /// A read that failed is asked again at once: the drive waits on no clock.
        return PhoneShell(window: window, account: account, defaults: defaults, on: phone, type: try PhoneApp.type(), readers: ChatReaders(pause: { _ in }))
    }

    func run() async {
        try? FileManager.default.removeItem(at: frames)
        do {
            try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
            try await kitSheet()
            try await firstRun()
            try await signedIn()
        } catch {
            check("the drive ran to its end", false, "\(error)")
        }
        print("drive: \(steps) steps, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }

    private func kitSheet() async throws {
        window.rootViewController = KitSheet(type: try PhoneApp.type())
        await settle()
        try await shot("kit-sheet")
        check("every control on the sheet is at least a finger tall", KitSheet.controls(in: window).allSatisfy { $0.bounds.height >= Look.touchTarget }, "\(KitSheet.controls(in: window).map(\.bounds.height))")
    }

    private func firstRun() async throws {
        try restart()
        var screen = try first()
        check("first run opens on Welcome", screen.text.first == "Welcome to Sail", "\(screen.text)")
        try await shot("first-run-welcome")

        type("not an address", in: screen.address)
        tap(screen.primary)
        await acted()
        check("a wrong address is said with what to do", screen.address.refusal.first == "That is not a control plane address." && screen.address.refusal.count == 2 && !screen.primary.busy, "\(screen.address.refusal)")
        try await shot("first-run-wrong-address")

        type(Planes.down, in: screen.address)
        tap(screen.primary)
        check("Continue says Connecting while it asks", screen.primary.title == "Connecting" && screen.primary.busy, screen.primary.title)
        await acted()
        check("an unreachable control plane is said with what to do and nothing spins", screen.address.refusal.first?.hasPrefix("Sail cannot reach") == true && screen.address.refusal.count == 2 && !screen.primary.busy, "\(screen.address.refusal)")
        try await shot("first-run-unreachable")

        type(Planes.good, in: screen.address)
        tap(screen.primary)
        await acted()
        check("a good address asks for the ticket", screen.text.first == "Enroll this iPhone", "\(screen.text)")
        try await shot("first-run-enroll")

        Self.passkey.fail(.cancelled)
        type("AAAA-BBBB-CCCC", in: screen.ticket)
        tap(screen.primary)
        await acted()
        check("the ticket leaves its field as it is read", (screen.ticket.input.text ?? "").isEmpty, screen.ticket.input.text ?? "")
        check("a cancelled passkey is said under the field, as no refusal", screen.ticket.help == "Nothing changed. Paste the ticket again to create your passkey." && screen.ticket.refusal.isEmpty, screen.ticket.help)
        try await shot("first-run-ticket-refused")

        if let link = screen.link { tap(link) } else { check("Enroll offers Sign In with Passkey", false, "no link") }
        await acted()
        check("a cancelled sheet leaves Welcome back with its sign-in to press", screen.text.first == "Welcome back" && !screen.primary.busy, "\(screen.text)")
        check("no field holds the keys on Welcome back, which has none", !screen.address.input.isFirstResponder && !screen.ticket.input.isFirstResponder, "")
        await until("the keyboard is down on Welcome back: its foot stands on the screen's own") { screen.view.keyboardLayoutGuide.layoutFrame.minY >= screen.view.bounds.maxY - screen.view.safeAreaInsets.bottom - Look.hairline }
        let laid = try places(screen)
        try await shot("first-run-welcome-back")

        Self.passkey.fail(.failed("The operation couldn’t be completed. (1004)"))
        tap(screen.primary)
        await acted()
        check("a refused passkey is said over the primary", screen.text.contains("iOS did not finish the passkey request."), "\(screen.text)")
        try await shot("first-run-passkey-refused")

        Self.passkey.fail(nil)
        tap(screen.primary)
        await acted()
        await listed()
        check("a passkey lands on Workspaces", shell.workspaces?.text.contains("harbor") == true && shell.firstRun == nil, "\(shell.workspaces?.text ?? [])")
        try await shot("workspaces-after-sign-in")
        screen = try await signOut()
        check("Sign Out returns to first run, on Welcome back", screen.text.first?.hasPrefix("Welcome back") == true, "\(screen.text)")
        let again = try places(screen), memory = SignInMemory(Self.defaults)
        check("Welcome back is laid out as it was before signing in", again == laid, "\(again) was \(laid)")
        check("the person's name stays for Welcome back", memory.plane.flatMap { memory.signIn(at: $0) }?.handle == "uday", "\(screen.text)")
        try await shot("signed-out")
    }

    private func signedIn() async throws {
        try restart(signedIn: true)
        check("a launch with a session goes straight to Workspaces", shell.workspaces != nil && shell.firstRun == nil, "")
        await shell.checking?.value
        await listed()
        guard let workspaces = shell.workspaces, let stack = workspaces.navigationController else { return check("Workspaces is shown", false, "") }
        check("the control plane heads the list over its projects", workspaces.text.first == workspaces.desk.model.person.named && workspaces.text.contains("harbor"), "\(workspaces.text)")
        try await shot("workspaces")

        guard let harbor = workspaces.list.groups.first?.rows.first(where: { $0.content.name == "harbor" }) else { return check("harbor is listed", false, "\(workspaces.text)") }
        tap(harbor)
        await until("harbor's workspaces are listed") { workspaces.list.groups.first?.rows.contains { $0.content.nested } == true }
        let rows = workspaces.list.groups.first?.rows ?? []
        check("a running workspace says nothing of its state", rows.first { $0.content.name == "dock" }?.content.end == nil, "\(workspaces.text)")
        check("a stopped workspace says Stopped", rows.first { $0.content.name == "pier" }?.content.end == "Stopped", "\(workspaces.text)")
        check("other people's workspaces are counted, not listed", workspaces.text.contains("Other people's · 1") && !workspaces.text.contains { $0.hasPrefix("quay") }, "\(workspaces.text)")
        try await shot("workspaces-project-open")

        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        await settle()
        check("the largest text size cuts no row's name", workspaces.list.groups.flatMap(\.rows).allSatisfy { !$0.cutsItsName }, "")
        try await shot("workspaces-largest-text")
        window.traitOverrides.preferredContentSizeCategory = .large
        await settle()

        guard let dock = workspaces.list.groups.first?.rows.first(where: { $0.content.name == "dock" }) else { return check("dock is listed", false, "\(workspaces.text)") }
        UIView.setAnimationsEnabled(true)
        tap(dock)
        await arrived(stack)
        UIView.setAnimationsEnabled(false)
        guard let page = stack.topViewController as? WorkspaceScreen else { return check("dock's page is pushed", false, "") }
        await page.asked?.value
        await settle()
        check("a workspace's page lists the person's live sessions", page.text.contains("Sessions") && page.text.contains("hi · Claude Code · Chat"), "\(page.text)")
        let lines = page.list.groups.flatMap(\.rows)
        check("a chat's row opens and a terminal's does not", lines.filter(\.isEnabled).count == 5 && lines.filter { !$0.isEnabled }.map(\.content.detail) == [SessionLine.terminal], "\(lines.map { "\($0.content.name) \($0.isEnabled)" })")
        check("the page says once where terminals open for now", page.list.groups.flatMap(\.words) == [SessionLine.terminalsOnTheMac], "\(page.text)")
        let back = backControl(of: stack)
        check("a pushed screen's way back is in the bar, where a finger lands", back.map(shows) == true, tree(stack.navigationBar))
        check("the system's back swipe is on", stack.interactivePopGestureRecognizer?.isEnabled == true, "")
        try await shot("workspace")
        UIView.setAnimationsEnabled(true)
        back?.sendActions(for: .touchUpInside)
        await arrived(stack)
        UIView.setAnimationsEnabled(false)
        check("a tap on the way back returns to Workspaces", stack.topViewController === workspaces, tree(stack.navigationBar))
        if stack.topViewController !== workspaces {
            stack.popToRootViewController(animated: false)
            await settle()
        }
        try await chatFromAWorkspace(on: stack)
        try await sessions()
        try await account()
    }

    /// A chat opened from its workspace's page: the conversation, its title in the bar, the tab
    /// bar out of the way; the way back returns to the page.
    private func chatFromAWorkspace(on stack: UINavigationController) async throws {
        guard let dock = shell.workspaces?.list.groups.first?.rows.first(where: { $0.content.name == "dock" }) else { return check("dock is still listed", false, "") }
        tap(dock)
        await arrived(stack)
        guard let page = stack.topViewController as? WorkspaceScreen else { return check("dock's page is pushed again", false, "") }
        await page.asked?.value
        await settle()
        guard let first = page.list.groups.flatMap(\.rows).first(where: \.isEnabled) else { return check("dock lists a chat", false, "\(page.text)") }
        tap(first)
        await arrived(stack)
        guard let chat = stack.topViewController as? ChatScreen else { return check("a chat's row opens the chat", false, "\(Swift.type(of: stack.topViewController))") }
        await until("the chat whose turn failed says the person's message and what failed") { self.said(chat).first == "hi" && chat.conversation.model.state == .error && self.said(chat).count >= 2 }
        check("a pushed chat says its title in the bar", chat.title == "hi" && barTitle("hi") != nil, "\(chat.title ?? "")")
        check("a pushed chat puts the tab bar away", !tabBarInSight, tabs.map { tree($0.tabBar) } ?? "no tabs")
        try await shot("chat-turn-failed")
        await back(on: stack)
        check("the way back from a chat returns to its workspace's page", stack.topViewController === page, "\(Swift.type(of: stack.topViewController))")
        await back(on: stack)
    }

    /// The Sessions tab, and a chat opened from it: read as it streams, read on after the app was
    /// away, and at the largest text size.
    private func sessions() async throws {
        guard let tabs, let screen = shell.sessions, let stack = screen.navigationController else { return check("Sessions is a tab", false, "") }
        await shell.sessionsDesk.asked?.value
        await settle()
        let badge = stack.tabBarItem.badgeColor.map { Self.rgb($0.resolvedColor(with: window.traitCollection)) }
        check("the Sessions tab counts the chats that need the person, on the accent", stack.tabBarItem.badgeValue == "1" && badge == Self.rgb(UIColor(Tint(window.traitCollection.look.accent))), "\(stack.tabBarItem.badgeValue ?? "none") on \(badge ?? [])")
        check("the tab bar is in sight and says Workspaces and Sessions", tabBarInSight && tabs.viewControllers?.map(\.tabBarItem.title) == [WorkspacesScreen.title, SessionsScreen.title], tree(tabs.tabBar))
        let icons = tabs.viewControllers?.map(\.tabBarItem.image) ?? []
        check("each tab wears the icon the Mac's rail shows for its place", icons.first??.isSymbolImage == true && icons.last??.isSymbolImage == false && icons.last??.size == CGSize(width: LineIcon.side, height: LineIcon.side), "\(icons)")
        tabs.selectedIndex = 1
        screen.loadViewIfNeeded()
        await settle()
        await shell.sessionsDesk.asked?.value
        await settle()
        let groups = screen.list.groups
        check("a session that needs the person is first", groups.map(\.head) == ["Needs you 1", "Working 1", "Error 1", "Chats 2", "Terminals 1"], "\(screen.text)")
        check("it is marked, and one working shows work under way", groups.first?.rows.map(\.content.lead) == [.needsYou] && groups.dropFirst().first?.rows.map(\.content.lead) == [.working], "")
        let marks = groups.flatMap(\.rows).flatMap { Self.all(NeedsYouMark.self, in: $0) }
        check("what needs the person wears the one state mark: the square in the accent, in its ring", marks.count == 1 && marks.first.map { $0.square.bounds.size == CGSize(width: NeedsYouPaint.side, height: NeedsYouPaint.side) && $0.bounds.width == NeedsYouPaint.side + 2 * NeedsYouPaint.ring } == true, "\(marks.map(\.frame))")
        check("a session says where it runs", groups.first?.rows.first?.content.detail == "dock · harbor", "\(screen.text)")
        check("a terminal is listed, opens nothing, and its group says where it opens for now", groups.last?.rows.allSatisfy { !$0.isEnabled } == true && groups.last?.words == [SessionLine.terminalsOnTheMac], "\(screen.text)")
        try await shot("sessions")

        guard let waiting = groups.first?.rows.first else { return }
        tap(waiting)
        await arrived(stack)
        guard let asked = stack.topViewController as? ChatScreen else { return check("the row that needs the person opens its chat", false, "") }
        let asking = "Needs you · Claude Code wants to run a command"
        await until("its chat says what it waits for") { self.said(asked).contains(asking) }
        check("it says that it needs the person once, in one whole line", said(asked).filter { $0.contains(ChatWords.needsYou) } == [asking], "\(said(asked))")
        check("the chat opened is the one that needs the person", asked.conversation.chat == Planes.needsYou && asked.conversation.model.state == .needsYou, "\(asked.conversation.chat ?? "")")
        try await shot("chat-needs-you")
        let listed = shell.sessionsDesk.asked
        await back(on: stack)
        check("back on Sessions, what it lists is asked again", shell.sessionsDesk.asked != listed, "")

        guard let chat = await open(Planes.working, from: screen, on: stack) else { return }
        await until("a chat with a turn open says it is working, and for how long") { chat.working.said == [ChatWords.working, "1:12"] && chat.working.window != nil }
        try await shot("chat-working")
        try await streamed(chat)
        try await awayAndBack(chat)
        _ = try Self.chats.append("turn_ended", to: Planes.working)
        Self.chats.turnOpen(Planes.working, false)
        Self.chats.end(Planes.working)
        await until("an ended chat says so, and nothing works") { self.said(chat).last == ChatWords.ended && chat.working.window == nil }
        try await shot("chat-ended")
        await back(on: stack)

        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        await settle()
        if let large = await open(Planes.working, from: screen, on: stack) {
            await until("the chat is whole at the largest text size") { self.said(large).last == ChatWords.ended }
            let blocks = Self.all(CodeBlock.self, in: large.transcript), bubbles = Self.all(MessageBubble.self, in: large.transcript)
            check("at the largest text size a code block scrolls sideways", blocks.first?.lines.scrolls == true, "\(blocks.first?.lines.contentSize ?? .zero) in \(blocks.first?.lines.bounds ?? .zero)")
            check("at the largest text size nothing is cut", bubbles.allSatisfy { $0.drawn.width <= $0.bounds.width + 1 } && Self.all(UILabel.self, in: large.transcript).filter { $0.numberOfLines == 0 }.allSatisfy { whole($0) }, "")
            let paragraphs = Self.all(MessageWords.self, in: large.transcript).filter { $0.text.hasPrefix("Paragraph") }, usual = TextStyle<TextFace.Sans>.body.size
            let grown = Double(try PhoneApp.type().font(.body, in: large.traitCollection).pointSize)
            func size(_ words: MessageWords) -> Double? { (words.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont).map { Double($0.pointSize) } }
            check("at the largest text size the agent's paragraphs are in the grown body face", paragraphs.count == 12 && grown > usual && paragraphs.allSatisfy { size($0) == grown }, "\(paragraphs.count) paragraphs at \(paragraphs.first.flatMap(size) ?? 0), the body is \(grown)")
            check("and each is whole, inside the column", paragraphs.allSatisfy { whole($0) && $0.convert($0.bounds, to: large.transcript).maxX <= large.transcript.bounds.maxX + 1 }, "\(paragraphs.map(\.frame.integral))")
            try await shot("chat-largest-text")
            window.traitOverrides.preferredContentSizeCategory = .large
            await settle()
            check("a text size chosen while a chat is open sets its paragraphs again", paragraphs.allSatisfy { size($0) == usual && whole($0) }, "\(paragraphs.first.flatMap(size) ?? 0), the body is \(usual)")
            await back(on: stack)
        }
        window.traitOverrides.preferredContentSizeCategory = .large
        try await longChat(from: screen, on: stack)
        tabs.selectedIndex = 0
        await settle()
    }

    /// A chat of two thousand messages: it opens at its newest line in a screen's worth of views,
    /// a streamed word costs its row alone, the person scrolls to its top in the same few views
    /// and stays where they read, at any text size, and Jump to Latest lands on the newest line.
    private func longChat(from screen: SessionsScreen, on stack: UINavigationController) async throws {
        let desk: ChatDesk = Self.chats, session = Planes.long, reply = String(repeating: "Two classes cover the berths. ", count: 7) + "Both pass."
        for number in 1 ... Self.messages / 2 {
            try desk.append("message", to: session, ["text": "Which tests cover berth \(number)?", "client_id": UUID().uuidString])
            try desk.append("text", to: session, ["text": "Reply \(number). \(reply)"])
        }
        _ = try desk.append("turn_ended", to: session)
        let before = Footprint.peak, clock = ContinuousClock(), tapped = clock.now
        guard let chat = await open(session, from: screen, on: stack) else { return }
        let transcript = chat.transcript, scroll = transcript.scroll, views = transcript.views
        func atFoot() -> Bool { transcript.pinned && abs(scroll.contentOffset.y - transcript.foot) <= 1 }
        func drawn(_ seq: Int64) -> Bool { chat.conversation.model.last == seq && chat.conversation.model.changed.isEmpty && chat.conversation.model.appended.isEmpty }
        let turns = await reached { chat.conversation.model.rows.count >= Self.messages && self.said(chat).last?.hasPrefix("Reply \(Self.messages / 2).") == true && atFoot() }
        let opened = clock.now - tapped, made = views.made
        check("a chat of \(Self.messages) messages opens at its newest line", turns < Self.turns, "not after \(turns) turns of the main queue: \(said(chat).suffix(2))")
        check("it opens in a screen's worth of views", made < Self.screenful, "\(made) views made for \(chat.conversation.model.rows.count) rows")
        try await shot("chat-long-foot")

        let measured = transcript.measured, shown = transcript.shownAgain
        for word in 1 ... Self.words {
            let seq = try desk.append("text", to: session, ["text": " word\(word)", "new_paragraph": false])
            _ = await reached { drawn(seq) }
        }
        check("each of \(Self.words) streamed words costs its own row, shown again and measured, and no view", views.made == made && transcript.shownAgain - shown == Self.words && transcript.measured - measured == Self.words && atFoot(), "\(views.made - made) views made, \(transcript.shownAgain - shown) rows shown again, \(transcript.measured - measured) measured")

        let estimated = scroll.contentSize.height
        var most = 0
        func up(to stop: Double) async {
            while scroll.contentOffset.y > stop + 1 {
                scroll.setContentOffset(CGPoint(x: 0, y: max(stop, scroll.contentOffset.y - scroll.bounds.height)), animated: false)
                await settle()
                most = max(most, transcript.rows.count)
            }
        }
        /// The row at the top of what is shown, and how far its top is above it.
        func reading() -> (row: Int, above: Double)? {
            let top = scroll.contentOffset.y + scroll.adjustedContentInset.top
            return chat.conversation.model.rows.indices.last { index in transcript.view(of: index).map { $0.frame.minY <= top } == true }.flatMap { index in transcript.view(of: index).map { (index, top - $0.frame.minY) } }
        }
        await up(to: estimated / 2)
        guard let read = reading() else { return check("a row is read in the middle of the chat", false, "\(scroll.contentOffset)") }
        check("scrolled up it offers Jump to Latest", !transcript.pinned && shows(transcript.jump), "")
        try await shot("chat-long-middle")
        _ = try desk.append("text", to: session, ["text": "Written while the person read above."])
        let seq = try desk.append("turn_ended", to: session)
        _ = await reached { drawn(seq) }
        check("what comes at the foot moves nothing under the person", reading().map { $0.row == read.row && abs($0.above - read.above) <= 1 } == true, "\(String(describing: reading())), was \(read)")
        await up(to: -scroll.adjustedContentInset.top)
        let length = scroll.contentSize.height / estimated
        check("the way to the top is made in the views of a few screens", most < Self.screenful && views.made < 2 * Self.screenful && said(chat).first == "hi", "at most \(most) views held, \(views.made) made in all; the first line is \(said(chat).first ?? "none")")
        check("the scroll bar keeps its length: the chat measured is within a tenth of the chat estimated", abs(length - 1) < Self.steady, "\(scroll.contentSize.height) pt measured, \(estimated) pt estimated")
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + 2 * scroll.bounds.height), animated: false)
        await settle()
        guard let below = reading() else { return check("a row is read two screens under the top", false, "\(scroll.contentOffset)") }
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        await settle()
        let grown = Self.all(MessageWords.self, in: transcript).filter(shows)
        check("a larger text size keeps the row the person reads at the top, and cuts nothing", reading().map { $0.row == below.row && abs($0.above - below.above) <= 1 } == true && !grown.isEmpty && grown.allSatisfy { whole($0) }, "\(String(describing: reading())), was \(below)")
        window.traitOverrides.preferredContentSizeCategory = .large
        await settle()
        check("and so does the size set back", reading().map { $0.row == below.row && abs($0.above - below.above) <= 1 } == true, "\(String(describing: reading())), was \(below)")

        tap(transcript.jump)
        await settle()
        check("Jump to Latest lands on the newest line", atFoot() && said(chat).last == "Written while the person read above." && transcript.jump.isHidden, "\(said(chat).suffix(2))")
        let memory = Footprint.peak - before
        check("a long chat holds little more memory than an empty one", memory < Self.megabytes, "\(memory) MB over what the app held before it opened")
        print("drive: measured a chat of \(Self.messages) messages: at its foot \(opened) and \(turns) turns of the main queue after the tap, \(made) views made to open, \(views.made) after the way to the top, at most \(most) held, the scroll's length \(length) of its estimate, peak resident memory \(Footprint.peak) MB, \(memory) MB over before the chat opened")
        await back(on: stack)
    }

    /// The long chat: how many messages, how many words stream into it, the most views a few
    /// screens of it take, how far its measured length may be from its estimate, and the most
    /// memory it may add, in MB.
    private static let messages = 2000, words = 100, screenful = 90, steady = 0.1, megabytes = 80.0

    /// The reply as it streams: a row grows in place, then its blocks, a tool call and Copy; the
    /// person scrolls up and stays there until Jump to Latest.
    private func streamed(_ chat: ChatScreen) async throws {
        let desk: ChatDesk = Self.chats, session = Planes.working
        try desk.append("text", to: session, ["text": "Two classes cover the berths."])
        await until("the reply's first words are on screen") { self.said(chat).contains("Two classes cover the berths.") }
        let rows = chat.transcript.rows.count, row = chat.transcript.rows.dropLast().last
        try desk.append("text", to: session, ["text": " I’ll run them to be sure.", "new_paragraph": false])
        await until("the reply grows as it streams") { self.said(chat).contains("Two classes cover the berths. I’ll run them to be sure.") }
        check("a streaming reply grows in its own row", chat.transcript.rows.count == rows && chat.transcript.rows.dropLast().last === row, "\(chat.transcript.rows.count) rows, were \(rows)")
        try desk.append("tool", to: session)
        await until("the working line speaks for the open call") { chat.working.said.first == "Run the tests" && chat.working.said.count == 3 }
        check("an open call is no row of its own yet", Self.all(ToolLine.self, in: chat.transcript).isEmpty, "")
        try desk.append("tool_done", to: session)
        await until("a call that ended is a row in its words") { Self.all(ToolLine.self, in: chat.transcript).count == 1 }
        let code = "let berths = harbor.piers.flatMap(\\.berths).filter { $0.length <= Berth.maximumLength && $0.isFree }\nassert(berths.count == 6)"
        let reply = "## The check\n\nIt reads **every** pier, see [the docs](https://example.com/docs) and `BerthTest`:\n\n```swift\n\(code)\n```\n\n- `BerthTest` checks sizes\n- `PierTest` checks the berths\n\n| Pier | Berths |\n|---|---:|\n| North | 4 |\n| South | 2 |\n\n> Six in all."
        try desk.append("text", to: session, ["text": reply])
        await until("a fenced block is a code block") { Self.all(CodeBlock.self, in: chat.transcript).count == 1 }
        guard let block = Self.all(CodeBlock.self, in: chat.transcript).first else { return }
        check("the code is as written and a long line scrolls sideways, never wrapped", block.code.trimmingCharacters(in: .newlines) == code && block.lines.scrolls, "\(block.lines.contentSize) in \(block.lines.bounds)")
        check("the reply has its heading, list, table and quote", ["The check", "•", "North", "Six in all."].allSatisfy { word in self.said(chat).contains { $0.contains(word) } }, "\(said(chat))")
        let board = UIPasteboard.withUniqueName()
        block.pasteboard = board
        tap(block.copy)
        check("Copy puts the block's code on the pasteboard", board.string == block.code, board.string ?? "nothing")
        try await shot("chat-streamed")

        for number in 1 ... 12 {
            try desk.append("text", to: session, ["text": "Paragraph \(number) of a longer answer, long enough that the conversation is taller than the screen."])
        }
        await until("a long reply is whole") { self.said(chat).contains { $0.hasPrefix("Paragraph 12") } }
        let scroll = chat.transcript.scroll
        check("while the person is at the foot the conversation follows its newest line", chat.transcript.pinned && abs(scroll.contentOffset.y - chat.transcript.foot) <= 1 && chat.transcript.jump.isHidden, "\(scroll.contentOffset.y) of \(chat.transcript.foot)")
        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        await settle()
        let top = scroll.contentOffset.y
        try desk.append("text", to: session, ["text": "The newest line."])
        await until("the newest line came") { self.said(chat).contains("The newest line.") }
        check("scrolled up, the conversation stays where the person reads and offers Jump to Latest", !chat.transcript.pinned && scroll.contentOffset.y == top && shows(chat.transcript.jump), "\(scroll.contentOffset.y), was \(top)")
        let jump = chat.transcript.jump, raised = chat.transcript.raised, above = CGPoint(x: jump.bounds.midX, y: jump.bounds.midY - Look.touchTarget / 2 + 1)
        check("Jump to Latest is the small button raised off the page, its touches a finger's reach tall", shows(raised) && raised.frame == jump.frame && raised.cast.count == Look.Shadow.raised.layers(window.traitCollection.look).count && abs(jump.bounds.height - ButtonSize.small.height) <= 0.5 && jump.point(inside: above, with: nil), "\(jump.frame) on \(raised.frame), \(raised.cast.count) layers")
        try await shot("chat-jump-to-latest")
        tap(chat.transcript.jump)
        await settle()
        check("Jump to Latest returns to the foot and goes", chat.transcript.pinned && abs(scroll.contentOffset.y - chat.transcript.foot) <= 1 && chat.transcript.jump.isHidden, "\(scroll.contentOffset.y) of \(chat.transcript.foot)")
    }

    /// The connection drops and the app is away: said once, and back in front the conversation
    /// is whole, each row once.
    private func awayAndBack(_ chat: ChatScreen) async throws {
        let before = chat.conversation.model.rows.map(\.id)
        await Self.chats.holding(1)
        Self.chats.restart()
        await until("a read that failed says Reconnecting, once") { self.said(chat).filter { $0 == "Reconnecting" }.count == 1 }
        try await shot("chat-reconnecting")
        let seq = try Self.chats.append("text", to: Planes.working, ["text": "Written while the app was away."])
        shell.activated()
        await until("back in front the chat has what was written meanwhile") { chat.conversation.model.last == seq }
        await shell.checking?.value
        await settle()
        let after = chat.conversation.model.rows.map(\.id)
        check("the conversation is whole, each row once", Set(after).count == after.count && after.starts(with: before) && said(chat).filter { $0.contains("Written while the app was away.") }.count == 1, "\(after)")
        check("it recovered by itself and says no more of it", !said(chat).contains("Reconnecting"), "\(said(chat))")
    }

    /// The chat `session`, opened by its row on Sessions.
    private func open(_ session: String, from screen: SessionsScreen, on stack: UINavigationController) async -> ChatScreen? {
        await shell.sessionsDesk.asked?.value
        await settle()
        let listed = zip(screen.list.groups, shell.sessionsDesk.list.groups).flatMap { zip($0.rows, $1.lines) }
        guard let row = listed.first(where: { $1.id == session })?.0 else {
            check("the chat is listed", false, "\(screen.text)")
            return nil
        }
        tap(row)
        await arrived(stack)
        let chat = stack.topViewController as? ChatScreen
        check("the row opens its chat", chat?.conversation.chat == session, "\(chat?.conversation.chat ?? "none")")
        chat?.now = { [weak chat] in (chat?.conversation.working?.since ?? Date()).addingTimeInterval(Self.turnRan) }
        return chat
    }

    /// The bar's way back, tapped where a finger lands.
    private func back(on stack: UINavigationController) async {
        let back = backControl(of: stack)
        check("the way back is in the bar", back.map(shows) == true, tree(stack.navigationBar))
        back?.sendActions(for: .touchUpInside)
        await arrived(stack)
    }

    private var tabs: UITabBarController? {
        window.rootViewController as? UITabBarController
    }

    /// Whether the tab bar is where a person sees it: shown, and on the screen.
    private var tabBarInSight: Bool {
        guard let bar = tabs?.tabBar else { return false }
        return shows(bar) && bar.convert(bar.bounds, to: window).intersects(window.bounds)
    }

    /// Every line the chat's screen says, top to bottom as it stands, whatever order its rows'
    /// views came into sight in.
    private func said(_ chat: ChatScreen) -> [String] {
        let scroll = chat.transcript.scroll
        let lines = Self.all(UIView.self, in: scroll).filter(shows).compactMap { view -> (place: CGRect, words: String)? in
            ((view as? UILabel)?.text ?? (view as? MessageWords)?.text).map { (view.convert(view.bounds, to: scroll), $0) }
        }
        return lines.filter { !$0.words.isEmpty }.sorted { ($0.place.midY.rounded(), $0.place.minX) < ($1.place.midY.rounded(), $1.place.minX) }.map(\.words)
    }

    /// Whether `words`, a label or the agent's text, are drawn in as much room as they need.
    private func whole(_ words: UIView) -> Bool {
        words.sizeThatFits(CGSize(width: words.bounds.width, height: .greatestFiniteMagnitude)).height <= words.bounds.height + 1
    }

    /// A launch after the last: the list as the person left it, then their account from the bar.
    private func account() async throws {
        try restart(signedIn: true, again: true)
        await shell.checking?.value
        await listed()
        guard let workspaces = shell.workspaces else { return check("Workspaces is shown", false, "") }
        await until("a project left open is open at the next launch, its workspaces listed") { workspaces.list.groups.first?.rows.contains { $0.content.nested } == true }
        guard let avatar = workspaces.avatar else { return check("the bar holds the person's initial", false, "") }
        let disc = avatar.drawn.size == CGSize(width: Look.avatarSide, height: Look.avatarSide), target = min(avatar.bounds.width, avatar.bounds.height) >= Look.touchTarget
        check("the bar's initial is the person's, on its disc under a finger's target", avatar.initial == "U" && disc && target, "\(avatar.initial) \(avatar.drawn) in \(avatar.bounds)")
        tap(avatar)
        await until("the account sheet is up") { self.shell.account?.viewIfLoaded?.window != nil }
        check("the account sheet says who is signed in and this iPhone", shell.account?.text.contains("This iPhone") == true, "\(shell.account?.text ?? [])")
        try await shot("account")
        _ = try await signOut()
        try await shot("signed-out-from-the-sheet")
    }

    private func restart(signedIn: Bool = false, again: Bool = false) throws {
        shell = try Self.fresh(window, signedIn: signedIn, again: again)
        shell.start()
    }

    private func first() throws -> FirstRunScreen {
        guard let screen = shell.firstRun else { throw LookError.missing("first run is not shown") }
        screen.loadViewIfNeeded()
        return screen
    }

    private func signOut() async throws -> FirstRunScreen {
        if shell.account == nil, let avatar = shell.workspaces?.avatar { tap(avatar) }
        await until("the account sheet is up") { self.shell.account?.viewIfLoaded?.window != nil }
        guard let sheet = shell.account else { throw LookError.missing("the account sheet is not shown") }
        tap(sheet.signOut)
        await until("first run is back with nothing over it") { self.shell.firstRun != nil && self.window.rootViewController?.presentedViewController == nil }
        let screen = try first()
        await settle()
        let centre = screen.primary.convert(CGPoint(x: screen.primary.bounds.midX, y: screen.primary.bounds.midY), to: window)
        let hit = window.hitTest(centre, with: nil)
        check("after Sign Out a finger reaches the primary", sequence(first: hit, next: { $0?.superview }).contains { $0 === screen.primary }, "it hit \(hit.map { "\(Swift.type(of: $0))" } ?? "nothing")")
        let listing = if case .loading = shell.desk.model.screen { false } else { true }
        check("after Sign Out no session, client or listing is left", shell.flow.standing == nil && !shell.flow.holdsASession() && Self.vault.sessions.isEmpty && shell.desk.client == nil && !listing && shell.workspaces == nil, "\(Self.vault.sessions.count) sessions, listing \(listing)")
        check("the control plane's address stays for the next sign-in", SignInMemory(Self.defaults).plane != nil, "\(String(describing: SignInMemory(Self.defaults).plane))")
        return screen
    }

    /// Where Welcome back's two links stand: one screen is laid out one way.
    private func places(_ screen: FirstRunScreen) throws -> [Int] {
        guard let change = screen.change, let link = screen.link else { throw LookError.missing("Welcome back shows no link") }
        window.layoutIfNeeded()
        return [change, link].flatMap { [$0.convert($0.bounds, to: window).minX, $0.convert($0.bounds, to: window).maxX] }.map { Int($0.rounded()) }
    }

    /// The stack of screens in front: the chosen tab's.
    private var front: UINavigationController? {
        let root = window.rootViewController
        return ((root as? UITabBarController)?.selectedViewController ?? root) as? UINavigationController
    }

    /// The bar's label that says `title`, where a person sees it.
    private func barTitle(_ title: String) -> UILabel? {
        guard let bar = front?.navigationBar else { return nil }
        return Self.all(UILabel.self, in: bar).first { $0.text == title && shows($0) }
    }

    /// The control a finger lands on where a bar's way back stands.
    private func backControl(of stack: UINavigationController) -> UIControl? {
        window.layoutIfNeeded()
        let bar = stack.navigationBar, leading = bar.effectiveUserInterfaceLayoutDirection == .leftToRight
        let reach = Look.Space.l + Look.touchTarget / 2
        let point = bar.convert(CGPoint(x: leading ? bar.bounds.minX + reach : bar.bounds.maxX - reach, y: bar.bounds.midY), to: window)
        return sequence(first: window.hitTest(point, with: nil), next: { $0?.superview }).compactMap { $0 as? UIControl }.first
    }

    private func shows(_ view: UIView) -> Bool {
        sequence(first: view, next: { $0.superview }).allSatisfy { !$0.isHidden && $0.alpha > 0 } && view.window != nil
    }

    private static func all<Kind: UIView>(_: Kind.Type, in view: UIView) -> [Kind] {
        view.subviews.flatMap { [$0 as? Kind].compactMap { $0 } + all(Kind.self, in: $0) }
    }

    /// What is under `view`, a line each: said when a step that looks for something there fails.
    private func tree(_ view: UIView, depth: Int = 0) -> String {
        let said = (view as? UILabel)?.text.map { " “\($0)”" } ?? ""
        let line = String(repeating: " ", count: depth) + "\(Swift.type(of: view)) \(view.frame.integral) alpha \(view.alpha)\(view.isHidden ? " hidden" : "")\(said)"
        return ([line] + view.subviews.map { tree($0, depth: depth + 1) }).joined(separator: "\n")
    }

    /// A push or a pop under way has ended: told by the transition itself, never by the clock.
    private func arrived(_ stack: UINavigationController) async {
        await settle()
        if let moving = stack.transitionCoordinator {
            await withCheckedContinuation { done in
                if !moving.animate(alongsideTransition: nil, completion: { _ in done.resume() }) { done.resume() }
            }
        }
        await settle()
    }

    /// A tap where a finger lands: the window's own hit test at the control's centre must find the
    /// control, enabled, before its action is sent.
    private func tap(_ control: UIControl) {
        window.layoutIfNeeded()
        let centre = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = window.hitTest(centre, with: nil)
        let found = sequence(first: hit, next: { $0?.superview }).contains { $0 === control }
        check("a tap at \(Int(centre.x)), \(Int(centre.y)) lands on \(Swift.type(of: control))", found && control.isEnabled, "it hit \(hit.map { "\(Swift.type(of: $0))" } ?? "nothing")")
        if found, control.isEnabled { control.sendActions(for: .touchUpInside) }
    }

    private func type(_ text: String, in field: TouchField) {
        field.input.text = text
        field.input.sendActions(for: .editingChanged)
    }

    /// The person's action under way has ended, and the screen has drawn it.
    private func acted() async {
        await shell.flow.underWay?.value
        await settle()
    }

    private func listed() async {
        await shell.desk.projectsAsked?.value
        await settle()
    }

    /// The main queue has run what was waiting on it, the screen has drawn two frames, and the
    /// window is laid out. The frames are the screen's own, not a time: UIKit carries a change of
    /// text size into a bar on the screen's next update, which hops of the main queue never reach.
    private func settle() async {
        for _ in 0 ..< 3 { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
        for _ in 0 ..< 2 { await ScreenFrame().next() }
        window.layoutIfNeeded()
    }

    /// Waits, a turn of the main queue at a time and never by the clock, until `holds`; the step
    /// fails when it still does not after `Self.turns` turns.
    private func until(_ what: String, _ holds: () -> Bool) async {
        let turns = await reached(holds)
        check(what, holds(), "not after \(turns) turns of the main queue")
    }

    /// How many turns of the main queue passed until `holds`: `Self.turns` when it never did.
    private func reached(_ holds: () -> Bool) async -> Int {
        var turns = 0
        while !holds(), turns < Self.turns {
            await settle()
            turns += 1
        }
        return turns
    }

    private static let turns = 2000
    /// How long an open turn has run in every frame, whenever the drive runs: 1:12.
    private static let turnRan = 72.0

    private func check(_ what: String, _ passed: Bool, _ found: String) {
        steps += 1
        if !passed { failed += 1 }
        print("drive: \(passed ? "ok" : "FAILED") \(what)\(passed ? "" : ": \(found)")")
    }

    /// The window as it stands, as a frame named for the look the simulator is in: `ci/drive` runs
    /// the drive once in each, set as a person sets it, in the system. (A look forced on the window
    /// alone never reached what the system hosts in a bar: its title, its way back and the avatar
    /// kept the look before, and a frame of it showed what no phone does.) Each frame is of a
    /// screen laid out one way, with its bar in the look it shows.
    private func shot(_ name: String) async throws {
        await settle()
        let style = window.traitCollection.userInterfaceStyle, word = style == .dark ? "dark" : "light", look = style == .dark ? Look.dark : Look.light
        let title = front?.topViewController?.title
        let label = title.flatMap(barTitle), worn = ([label, shell.workspaces?.avatar] as [UIView?]).compactMap { $0 }.filter(shows)
        check("the bar wears the \(word) look in \(name)", worn.allSatisfy { $0.traitCollection.userInterfaceStyle == style }, "\(worn.map { "\(Swift.type(of: $0)) style \($0.traitCollection.userInterfaceStyle.rawValue)" })")
        if let label {
            let ink = (label.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor ?? label.textColor).resolvedColor(with: label.traitCollection)
            check("the bar's title is the \(word) look's ink in \(name)", Self.rgb(ink) == Self.rgb(UIColor(look.text)), "\(Self.rgb(ink))")
        }
        let unsure = Self.all(UIView.self, in: window).filter { ours($0) && $0.hasAmbiguousLayout }
        check("\(name) is laid out one way", unsure.isEmpty, unsure.map { "\(Swift.type(of: $0)) \($0.frame.integral)" }.joined(separator: ", "))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        guard let png = image.pngData() else { throw LookError.missing("no frame of \(name)") }
        try png.write(to: frames.appending(path: String(format: "%02d-%@-%@.png", shots, name, word)))
        shots += 1
    }

    /// A view the app laid out and a person sees: under a screen's own view, and under no bar,
    /// refresh control or other view the system lays out for itself.
    private func ours(_ view: UIView) -> Bool {
        let above = Array(sequence(first: view, next: { $0.superview }))
        let system = above.contains { $0 is UINavigationBar || $0 is UITabBar || $0 is UIRefreshControl || String(describing: Swift.type(of: $0)).hasPrefix("_") }
            || above.dropFirst().contains { $0 is UITextField || $0 is UITextView }
        return !system && above.allSatisfy { !$0.isHidden } && above.contains { $0 is TouchList || $0 is Transcript || $0 is UIStackView || $0 is UIControl }
    }

    private static func rgb(_ colour: UIColor) -> [Int] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        colour.getRed(&red, green: &green, blue: &blue, alpha: nil)
        return [red, green, blue].map { Int(($0 * 255).rounded()) }
    }

    private var shots = 1
}

/// The screen's next frame, awaited once.
@MainActor
private final class ScreenFrame: NSObject {
    private var drawn: CheckedContinuation<Void, Never>?

    func next() async {
        await withCheckedContinuation { drawn in
            self.drawn = drawn
            CADisplayLink(target: self, selector: #selector(tick)).add(to: .main, forMode: .common)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        link.invalidate()
        drawn?.resume()
        drawn = nil
    }
}
