import AppKit
import SailAPI
import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import Testing

/// A release of Sail staged for the control plane's version is said by one toast over every tab,
/// and over Workspaces and Account, which floats and stays until closed; its Restart quits as any
/// quit does, and the quit puts the release in the app's place, opening it again only when Restart
/// asked for the quit. The release is checked at launch, every six hours, when a runner's terminal
/// attaches again, and when the person asks (Sail ▸ Check for Updates, beside About Sail).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct AppUpdateOfferTests {
    static let said = "Sail 0.81.0 is ready · It opens next time Sail starts."

    /// An installed bundle of release 0.80.0, and seams that hand it release 0.81.0's, every check
    /// of which passes, as a signed release's would; or, `missing`, whose download fails.
    static func release(missing: Bool = false) throws -> (installed: URL, seams: AppUpdate.Seams) {
        let root = FileManager.default.temporaryDirectory.appending(path: "sail-update-\(UUID().uuidString.prefix(8))")
        func bundle(_ at: URL, _ release: String) throws {
            try FileManager.default.createDirectory(at: at.appending(path: "Contents"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: [AppUpdate.releaseKey: release], format: .xml, options: 0).write(to: at.appending(path: "Contents/Info.plist"))
        }
        let installed = root.appending(path: "Applications/Sail.app"), new = root.appending(path: "release/Sail.app"), zip = root.appending(path: "zip")
        try bundle(installed, "0.80.0")
        try bundle(new, "0.81.0")
        try Data("zip".utf8).write(to: zip)
        let digest = "4a70fe9aa6436e02c2dea340fbd1e352e4ef2d8ce6ca52ad25d4b95471fc8bf2"
        let seams = AppUpdate.Seams(fetch: { url in
            if missing { throw URLError(.fileDoesNotExist) }
            let copy = root.appending(path: "fetched-\(UUID().uuidString)")
            if url.pathExtension == "sha256" { try Data(digest.utf8).write(to: copy) } else { try FileManager.default.copyItem(at: zip, to: copy) }
            return copy
        }, unpack: { _, folder in
            try FileManager.default.copyItem(at: new, to: folder.appending(path: "Sail.app"))
        }, trusted: { _ in true }, log: { _ in })
        return (installed, seams)
    }

    static func signedIn(_ version: String?, reached: Bool = true) throws -> SignedIn {
        let plane = try ControlPlane(address: "sail.example.com"), whoami = Whoami(fde: "uday", role: .known(.member), capabilities: [.known(.read)], version: version)
        return SignedIn(controlPlane: plane, fde: "uday", until: .distantFuture, whoami: reached ? .success(whoami) : .failure(AccountRefusal(.unreachable("offline"), at: plane, step: .asking)))
    }

    /// Who is signed in, as a control plane at release `version` answers.
    static func whoami(_ version: String) throws -> Exchange {
        try Exchange("whoami").altered(at: ["version"], to: version)
    }

    /// A shell launched signed in at a control plane of release `version`, following an installed
    /// 0.80.0 (``release(missing:)``), its waits between checks held by `waits`: the launch's check
    /// answered and what it fetched staged.
    static func launched(at version: String, missing: Bool = false, waits: HeldWaits = HeldWaits()) async throws -> (ShellApp, AppUpdate, Desk) {
        let desk = try Desk([])
        await desk.answer(try Self.whoami(version))
        let shell = try WelcomeViewTests.shell(desk, defaults: WelcomeViewTests.reached(), vault: OneSession(fde: "uday", lasts: AccountPaneTests.month))
        let (installed, seams) = try Self.release(missing: missing)
        let updates = AppUpdate(own: "0.80.0", installed: installed, seams: seams)
        shell.updateWait = { await waits.sleep($0) }
        shell.follow(updates)
        await shell.checking?.value
        await updates.checking?.value
        return (shell, updates, desk)
    }

    /// What the toasts a person can see in the shell's window say: shown, in no hidden section,
    /// and not fading out.
    static func seen(_ shell: ShellApp) -> [String] {
        func toasts(in view: NSView) -> [Toast] {
            view.subviews.flatMap { ($0 as? Toast).map { [$0] } ?? toasts(in: $0) }
        }
        let shown = shell.window.contentView.map(toasts(in:)) ?? []
        return shown.filter { !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0 }.map { [$0.says.words, $0.says.detail].compactMap(\.self).joined(separator: " · ") }
    }

    /// Presses the button titled `title` on the toast over Workspaces and Account.
    static func press(_ title: String, on shell: ShellApp) throws {
        let button = try #require(shell.news.toasts.lazy.flatMap { [$0.action, $0.close] }.first { !$0.isHidden && $0.title == title }, "no toast shows \(title)")
        _ = button.sendAction(button.action, to: button.target)
    }

    /// The words of the alert `shell` showed over its window, once it shows, and the sheet ended;
    /// nil with none.
    static func sheetSays(_ shell: ShellApp) async -> [String]? {
        let shown = await RunnerTabTests.until { shell.window.attachedSheet != nil }
        guard shown, let alert = shell.told, let sheet = shell.window.attachedSheet, sheet === alert.window else { return nil }
        shell.window.endSheet(sheet)
        return [alert.messageText, alert.informativeText]
    }

    /// The release the bundle at `bundle` says it is.
    static func release(of bundle: URL) -> String? {
        (try? Data(contentsOf: bundle.appending(path: "Contents/Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }?[AppUpdate.releaseKey] as? String
    }

    /// The toast floats over the selected tab's corner and moves nothing: the content stands where
    /// it stood and only the stack's own views are laid out as it comes and goes. Its time never
    /// runs out; a tab chosen again shows it still; Restart asks for the quit, and × closes it.
    @Test func aReleaseStagedIsSaidOverTheTabsFloatsAndStaysUntilClosed() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, _) = try await FilesDropTests.bench(door, waits)
        var restarts = 0
        bench.onRestart = { restarts += 1 }
        let stood = bench.contentStands, passes = LayoutPasses.ran
        bench.updateReady = "0.81.0"
        bench.window?.layoutIfNeeded()
        #expect(bench.toastsSaid == [Self.said] && bench.contentStands == stood, "said \(bench.toastsSaid), the content at \(bench.contentStands), not \(stood)")
        let tab = try #require(bench.model.selectedTab), view = try #require(bench.tabViews[tab.id])
        #expect(FilesDropTests.inTheCorner(try FilesDropTests.corner(bench), of: view.frame))
        let left = bench.toasts.onLeft
        var timeUp: [Int] = []
        bench.toasts.onLeft = { timeUp.append($0); left($0) }
        await waits.end(.seconds(Look.Timing.toastStays))
        #expect(await RunnerTabTests.until { timeUp == [WorkbenchView.updateToast] }, "its time never ran out")
        #expect(bench.toastsSaid == [Self.said], "the toast went when its time was up")
        bench.showDrops()
        #expect(bench.toastsSaid == [Self.said])
        try FilesDropTests.press("Restart", in: bench)
        #expect(restarts == 1 && bench.updateReady == "0.81.0")
        try FilesDropTests.press("Close", in: bench)
        bench.toasts.settle()
        bench.window?.layoutIfNeeded()
        #expect(bench.updateReady == nil && bench.toasts.items.isEmpty && bench.contentStands == stood && restarts == 1)
        let laid = FilesDropTests.laidOut(since: passes)
        #expect(laid.isSubset(of: FilesDropTests.toastsOwn), "the toast laid out \(laid.subtracting(FilesDropTests.toastsOwn).sorted())")
        _ = shell
    }

    /// A check that reached the control plane stages its release and says it; one that did not
    /// reach it asks nothing. Any quit then puts the release in the app's place; only a quit that
    /// Restart asked for opens the app again.
    @Test(arguments: [false, true]) func theQuitPutsTheReleaseInPlaceAndOnlyRestartOpensItAgain(_ restart: Bool) async throws {
        let shell = try WorkbenchLookTests.shell(.light), (installed, seams) = try Self.release()
        var quits = 0, opened: [URL] = []
        shell.terminateAgain = { quits += 1 }
        shell.relaunch = { opened.append($0) }
        shell.follow(AppUpdate(own: "0.80.0", installed: installed, seams: seams))
        let updates = try #require(shell.updates)
        shell.flow.show(try Self.signedIn("0.81.0", reached: false))
        #expect(updates.checking == nil, "a check that did not reach the control plane fetched")
        shell.flow.show(try Self.signedIn("0.81.0"))
        await updates.checking?.value
        #expect(shell.thisMac.updateReady == "0.81.0" && updates.staged?.version == "0.81.0")
        if restart {
            try FilesDropTests.press("Restart", in: shell.thisMac)
            #expect(shell.restarting && quits == 1)
        }
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(Self.release(of: installed) == "0.81.0", "the release did not take the app's place")
        #expect(opened == (restart ? [installed] : []))
    }

    /// Restart asks what any quit asks: Cancel on unsaved text keeps the app open and forgets the
    /// restart, so a later quit does not open it again; Discard quits, opening it again.
    @Test(arguments: [FilePaneTests.QuitEnd.cancel, .discard]) func aRestartCancelledAtTheQuitQuestionIsForgotten(_ end: FilePaneTests.QuitEnd) async throws {
        let (_, shell, _, _, pane) = try await FilePaneTests.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        var replies: [Bool] = [], again = 0
        shell.answerTerminate = { replies.append($0) }
        shell.terminateAgain = { again += 1 }
        pane.editor.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        shell.follow(nil)
        shell.thisMac.onRestart()
        #expect(shell.restarting && again == 1)
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateLater)
        let window = try #require(pane.window)
        #expect(await RunnerTabTests.until(5) { window.attachedSheet != nil }, "no question was asked")
        window.endSheet(try #require(window.attachedSheet), returnCode: end == .cancel ? .alertThirdButtonReturn : .alertSecondButtonReturn)
        #expect(await RunnerTabTests.until(5) { !replies.isEmpty })
        #expect(shell.restarting == (end == .discard) && replies == [false] && again == (end == .discard ? 2 : 1))
    }

    /// The Mac's own checks: the Security framework takes a bundle only as the requirement asks
    /// (Calculator is Apple's, so it meets Apple's anchor and no Developer ID team's), an unsigned
    /// folder meets nothing, and `ditto` unpacks a zip made as the release makes it into Sail.app.
    @Test func theSignatureCheckAndTheUnpackAreTheMacsOwn() async throws {
        let calculator = URL(filePath: "/System/Applications/Calculator.app")
        #expect(AppUpdate.Seams.signed(calculator, meets: "anchor apple"), "the Security framework took no signature at all")
        #expect(!AppUpdate.Seams.signed(calculator, meets: try #require(AppUpdate.requirement(team: "AB12CD34EF", identifier: "com.apple.calculator"))))
        let root = FileManager.default.temporaryDirectory.appending(path: "sail-unpack-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "made/Sail.app/Contents"), withIntermediateDirectories: true)
        try Data("new".utf8).write(to: root.appending(path: "made/Sail.app/Contents/which"))
        #expect(!AppUpdate.Seams.signed(root.appending(path: "made/Sail.app"), meets: "anchor apple"), "an unsigned bundle was taken")
        let ditto = try Process.run(URL(filePath: "/usr/bin/ditto"), arguments: ["-c", "-k", "--keepParent", root.appending(path: "made/Sail.app").path, root.appending(path: "Sail.zip").path])
        ditto.waitUntilExit()
        try FileManager.default.createDirectory(at: root.appending(path: "into"), withIntermediateDirectories: true)
        try await AppUpdate.Seams.unpack(root.appending(path: "Sail.zip"), into: root.appending(path: "into"))
        #expect(try String(contentsOf: root.appending(path: "into/Sail.app/Contents/which"), encoding: .utf8) == "new")
        await #expect(throws: (any Error).self) { try await AppUpdate.Seams.unpack(root.appending(path: "made/Sail.app/Contents/which"), into: root.appending(path: "into")) }
    }

    /// Every launch opens on Workspaces, where the launch's check stages the release: the toast says
    /// it there and on Account as over the tabs, one toast wherever the person is, and its Restart
    /// and × work from there. (A relaunch said it only over the tabs, out of sight behind Workspaces.)
    @Test func aReleaseTheLaunchStagesIsSaidOnWorkspacesWhereEveryLaunchOpens() async throws {
        let (shell, updates, _) = try await Self.launched(at: "0.81.0")
        defer { shell.window.orderOut(nil) }
        var quits = 0
        shell.terminateAgain = { quits += 1 }
        #expect(updates.staged?.version == "0.81.0" && shell.rail.selected == .workspaces)
        #expect(Self.seen(shell) == [Self.said], "on Workspaces the person sees \(Self.seen(shell))")
        shell.select(.sessions)
        #expect(Self.seen(shell) == [Self.said] && shell.news.items.isEmpty, "in Sessions the person sees \(Self.seen(shell))")
        shell.select(.account)
        #expect(Self.seen(shell) == [Self.said], "on Account the person sees \(Self.seen(shell))")
        try Self.press("Restart", on: shell)
        #expect(shell.restarting && quits == 1)
        try Self.press("Close", on: shell)
        shell.news.settle()
        #expect(Self.seen(shell).isEmpty && shell.thisMac.updateReady == nil)
        shell.select(.sessions)
        #expect(Self.seen(shell).isEmpty, "a toast closed on Account came back over the tabs")
    }

    /// While the app runs it checks again every six hours, a wait the test holds and ends: a
    /// release its control plane moved to meanwhile is staged and said with no launch, activation
    /// or sign-in, and the waits go on.
    @Test func everySixHoursTheAppChecksItsControlPlanesReleaseAgain() async throws {
        let waits = HeldWaits()
        let (shell, updates, desk) = try await Self.launched(at: "0.80.0", waits: waits)
        defer { shell.window.orderOut(nil) }
        #expect(ShellApp.updateEvery == .seconds(6 * 60 * 60))
        #expect(updates.staged == nil && Self.seen(shell).isEmpty)
        await desk.answer(try Self.whoami("0.81.0"))
        for round in 2 ... 3 {
            let before = shell.checking
            await waits.end(ShellApp.updateEvery)
            try #require(await RunnerTabTests.until { shell.checking != before }, "nothing was asked \(round - 1) times six hours on")
            await shell.checking?.value
            await updates.checking?.value
            let asked = await desk.asked.filter { $0 == "GET /v1/whoami" }.count
            #expect(asked == round && updates.staged?.version == "0.81.0" && Self.seen(shell) == [Self.said], "round \(round): asked \(asked)")
        }
    }

    /// A runner's terminal that attaches again after its connection dropped, as when its server
    /// restarted for an upgrade, tells the shell once; its first attach tells nothing. Told, the
    /// shell asks who is signed in, and the release that answer names is staged and said.
    @Test func aTerminalAttachedAgainAfterADropHasTheReleaseChecked() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        door.hold("uday-dock-1")
        let shell = try WorkbenchLookTests.shell(.light), bench = shell.thisMac, tickets = DoorTickets(door)
        bench.signedIn = { ("uday", tickets) }
        bench.terminalReconnectWait = { _ in }
        bench.isHidden = false
        var told = 0
        bench.onReconnected = { told += 1 }
        let id = bench.model.newTab(session: "uday-dock-1", place: .workspace(project: "harbor", name: "dock"))
        bench.makeView(try #require(bench.model.panes[id]), start: .attach, points: 15)
        bench.setFrameSize(NSSize(width: 1180, height: 600))
        bench.apply()
        let pane = try #require(bench.model.selectedTab.flatMap { bench.panes[$0.focused] })
        try #require(await RunnerTabTests.until(10) { pane.attaches == 1 }, "the terminal never attached")
        #expect(told == 0, "a first attach was taken for a reconnect")
        door.cut("uday-dock-1")
        try #require(await RunnerTabTests.until(10) { pane.attaches == 2 }, "the terminal never attached again: \(pane.status.says ?? "nothing said")")
        #expect(told == 1)
        pane.detach()

        let (launched, updates, desk) = try await Self.launched(at: "0.80.0")
        defer { launched.window.orderOut(nil) }
        await desk.answer(try Self.whoami("0.81.0"))
        let before = launched.checking
        launched.thisMac.onReconnected()
        #expect(launched.checking != before)
        await launched.checking?.value
        await updates.checking?.value
        #expect(updates.staged?.version == "0.81.0" && Self.seen(launched) == [Self.said])
    }

    /// Sail ▸ About Sail, then Check for Updates, first in the app's menu as on every Mac, with no
    /// "…": About is always on; Check for Updates is off, saying why, for a build that is no release
    /// (it never updates itself) and while no one is signed in (the app follows its control plane).
    @Test func aboutAndCheckForUpdatesLeadTheSailMenuAndCheckIsOffWhereNothingCanBeChecked() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        let app = try #require(shell.menu().items.first?.submenu)
        let about = app.items[0], check = app.items[1]
        #expect(about.title == "About Sail" && about.action == #selector(ShellApp.showAbout(_:)) && about.target === shell)
        #expect(check.title == "Check for Updates" && check.action == #selector(ShellApp.checkForUpdates(_:)) && check.target === shell && app.items[2].isSeparatorItem)
        #expect(app.items.allSatisfy { !$0.title.contains("…") && !$0.title.contains("...") })
        #expect(!shell.validateMenuItem(check) && check.toolTip == "This build of Sail is not a release, so it does not update itself.")
        let (installed, seams) = try Self.release()
        shell.follow(AppUpdate(own: "0.80.0", installed: installed, seams: seams))
        #expect(!shell.validateMenuItem(check) && check.toolTip == "Sail follows the release of the control plane you sign in to.")
        shell.flow.show(try Self.signedIn("0.80.0"))
        #expect(shell.validateMenuItem(check) && check.toolTip == nil)
        shell.flow.show(nil)
        #expect(!shell.validateMenuItem(check))
    }

    enum Asked: String, CaseIterable {
        case found, upToDate, unreachable, notDownloaded
    }

    /// Check for Updates asks who is signed in, then checks the release that answer names: a
    /// release found is said by its toast, wherever the person is, with no sheet; up to date, or
    /// not checked, why, in plain words in a sheet over the window.
    @Test(arguments: Asked.allCases) func checkForUpdatesSaysWhatItFound(_ asked: Asked) async throws {
        let (shell, updates, desk) = try await Self.launched(at: "0.80.0", missing: asked == .notDownloaded)
        defer { shell.window.orderOut(nil) }
        let plane = try #require(shell.flow.standing).controlPlane.named
        switch asked {
        case .found, .notDownloaded: await desk.answer(try Self.whoami("0.81.0"))
        case .upToDate: break
        case .unreachable: await desk.forget("GET /v1/whoami")
        }
        shell.checkForUpdates(nil)
        let checking = try #require(shell.askedForUpdates)
        shell.checkForUpdates(nil)
        #expect(shell.askedForUpdates == checking, "a second Check for Updates asked again")
        await checking.value
        let whoamis = await desk.asked.filter { $0 == "GET /v1/whoami" }.count
        #expect(whoamis == 2 && shell.askedForUpdates == nil, "who is signed in was asked \(whoamis) times")
        switch asked {
        case .found:
            #expect(updates.staged?.version == "0.81.0" && Self.seen(shell) == [Self.said] && shell.window.attachedSheet == nil)
        case .upToDate:
            #expect(await Self.sheetSays(shell) == ["Sail 0.80.0 is up to date", "It is the release your control plane runs."])
        case .unreachable:
            #expect(await Self.sheetSays(shell) == ["Sail could not check for updates", AccountPage.unreachable(at: plane, on: .mac).joined(separator: " ")])
        case .notDownloaded:
            #expect(await Self.sheetSays(shell) == ["Sail could not check for updates", "Sail 0.81.0 could not be downloaded from GitHub."])
            #expect(updates.staged == nil && Self.seen(shell).isEmpty)
        }
    }

    /// About Sail says a release by its number with its build after it, and any other build by the
    /// release it comes after with its build said to be no release, as ci/bundle writes their
    /// Info.plist; signed in, it says the release the control plane runs.
    @Test func aboutSailSaysTheReleaseItsBuildAndTheControlPlanesRelease() throws {
        let release = ShellApp.aboutVersion(["CFBundleShortVersionString": "0.82.2", "CFBundleVersion": "356", "SailRelease": "0.82.2"])
        #expect(release?.version == "0.82.2" && release?.build == "356")
        let main = ShellApp.aboutVersion(["CFBundleShortVersionString": "0.82.2", "CFBundleVersion": "360", "SailRelease": ""])
        #expect(main?.version == "0.82.2" && main?.build == "360, not a release")
        #expect(ShellApp.aboutVersion([:]) == nil, "a build with no version took AppKit's place")
        let shell = try WorkbenchLookTests.shell(.light)
        let info: [String: Any] = ["CFBundleShortVersionString": "0.80.0", "CFBundleVersion": "350", "SailRelease": "0.80.0"]
        let signedOut = shell.aboutOptions(info)
        #expect(signedOut[.applicationVersion] as? String == "0.80.0" && signedOut[.version] as? String == "350" && signedOut[.credits] == nil)
        let signedIn = try Self.signedIn("0.81.0")
        shell.flow.show(signedIn)
        let credits = shell.aboutOptions(info)[.credits] as? NSAttributedString
        #expect(credits?.string == "\(signedIn.controlPlane.named) runs Sail 0.81.0.")
    }
}
