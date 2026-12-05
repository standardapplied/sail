import AppKit
import SailAPI
import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import Testing

/// A release of Sail staged for the control plane's version is said by one toast over every tab,
/// which floats and stays until closed; its Restart quits as any quit does, and the quit puts the
/// release in the app's place, opening it again only when Restart asked for the quit.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct AppUpdateOfferTests {
    static let said = "Sail 0.81.0 is ready · It opens next time Sail starts."

    /// An installed bundle of release 0.80.0, and seams that hand it release 0.81.0's, every check
    /// of which passes, as a signed release's would.
    static func release() throws -> (installed: URL, seams: AppUpdate.Seams) {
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
        bench.window?.layoutIfNeeded()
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
}
