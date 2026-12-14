import AppKit
import Foundation
@testable import SailAPI
import SailFiles
import SailLook
@testable import SailShell
import SailTerminal
import SailTerminalWire
import Testing

/// What a stage asks of its host and tells it, in order: a host with nothing beside the stage.
@MainActor
final class StageHost: FilesStageHost {
    enum Told: Equatable {
        case head, following, redraw, slid, keys, dismissed, drops
    }

    var filesRoots: [String: FileName] = [:]
    var told: [Told] = []

    func starts(_: String) -> Bool {
        true
    }
    var waitsAsked = 0, foldersAsked = 0
    var filesTickets: (any TicketSource)? {
        nil
    }

    var reconnectWait: @Sendable (Duration) async throws -> Void {
        RunnerTabTests.unending
    }

    var dropWait: @Sendable (Duration) async throws -> Void {
        waitsAsked += 1
        return RunnerTabTests.unending
    }

    var downloadsFolder: String {
        foldersAsked += 1
        return FileManager.default.temporaryDirectory.path
    }

    var windowSeen: @MainActor (NSWindow?) -> Bool {
        { _ in false }
    }

    var startWorkspace: @MainActor (String, String) async -> [String]? {
        { _, _ in nil }
    }

    var showInFinder: @MainActor ([String]) -> Void {
        { _ in }
    }

    func pasteTarget(beside _: FilesStage) -> (@MainActor (String) -> Void)? {
        nil
    }

    func filesHeadChanged(in _: FilesStage) { told.append(.head) }
    func filesFollowingChanged(in _: FilesStage) { told.append(.following) }
    func filesRedraw(_: FilesStage) { told.append(.redraw) }
    func filesSlid(in _: FilesStage) { told.append(.slid) }
    func filesGaveUpKeys(in _: FilesStage) { told.append(.keys) }
    func filesDismissed(in _: FilesStage) { told.append(.dismissed) }
    func dropsChanged(in _: FilesStage) { told.append(.drops) }
    func drop(_: DropRequest, landedAs _: [FileName], in _: FilesStage) {}
}

/// A stage stands in any view it is given, knowing nothing of what its host keeps beside it: its
/// views are added there for the host to place, its root and its drops come from the host.
@MainActor
struct FilesStageTests {
    /// A stage of `host`, in the test fonts and the light look.
    static func stage(_ host: StageHost) throws -> FilesStage {
        let defaults = try #require(UserDefaults(suiteName: "sail.stage-\(UUID().uuidString)"))
        return FilesStage(
            host: host, look: .light, mono: try LabelFont(directory: LookTests.fonts), titles: try TitleFont(directory: LookTests.fonts), defaults: defaults, home: NSHomeDirectory(),
            dividing: "the conversation and the file"
        )
    }

    static func local(_ folder: URL) -> FilesPlace {
        .local(LocalWorkspace(path: folder.path, name: folder.lastPathComponent, shownPath: folder.path, isHome: false, presence: .found))
    }

    @Test func itsViewsStandHiddenWhereItIsPutUntilItIsPutAway() throws {
        let host = StageHost(), stage = try Self.stage(host), room = NSView()
        stage.stand(in: room)
        #expect(room.subviews == [stage.divider] && stage.divider.isHidden && stage.divider.accessibilityLabel() == "Divider between the conversation and the file", "\(room.subviews)")
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-stage-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let panel = stage.makePanel(Self.local(folder))
        #expect(stage.panel === panel && room.subviews == [stage.divider, panel.shadowView, panel, panel.edge] && panel.isHidden && panel.edge.isHidden, "\(room.subviews)")
        #expect(host.told.isEmpty && !stage.wantsConnection, "making the panel told the host \(host.told)")
        panel.onDismiss()
        #expect(host.told == [.dismissed])
        stage.putAway()
        #expect(stage.panel == nil && room.subviews == [stage.divider], "\(room.subviews)")
    }

    /// A root the person opens is kept by the host, which a panel made again for that workspace
    /// starts from, and its head is said again.
    @Test func theRootIsTheHostsToKeep() throws {
        let host = StageHost(), stage = try Self.stage(host)
        stage.stand(in: NSView())
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-stage-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder.appending(path: "src"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let place = Self.local(folder), src = FileName(folder.appending(path: "src").path)
        stage.makePanel(place).onRoot(src)
        #expect(host.filesRoots == [place.key: src] && host.told == [.head])
        stage.putAway()
        #expect(stage.makePanel(place).tree.root == src)
    }

    /// Its drops are made once, at the first ask, waiting by the host's wait; a download from a
    /// runner's workspace lands where the host says, and one from this Mac's makes none.
    @Test func itsDropsAreMadeOnceAndEndWithIt() throws {
        let host = StageHost(), stage = try Self.stage(host)
        stage.stand(in: NSView())
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-stage-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        stage.makePanel(Self.local(folder)).onDownload([FileName(folder.appending(path: "a.txt").path)])
        #expect(stage.drops == nil && host.foldersAsked == 0, "a download from this Mac's workspace was queued")
        stage.putAway()
        stage.makePanel(.runner(project: "harbor", name: "dock")).onDownload([FileName("/workspace/a.txt")])
        let drops = try #require(stage.drops, "a download from the runner was not queued")
        #expect(stage.dropsMade() === drops && host.waitsAsked == 1 && host.foldersAsked == 1 && host.told.contains(.drops))
        stage.end()
        #expect(stage.drops == nil && stage.dropsMade() !== drops && host.waitsAsked == 2)
        stage.endDrops()
    }

    /// A file opened where no one sees the window lands at once, the host told to connect, place it
    /// again and give it the keys; closed, it goes at once, the host told to connect and draw again,
    /// and given the keys back.
    @Test func aFileOpenedAndClosedTellsTheHostInTurn() throws {
        let host = StageHost(), stage = try Self.stage(host), room = NSView()
        stage.stand(in: room)
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-stage-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let panel = stage.makePanel(Self.local(folder))
        let name = FileName("notes.txt"), entry = FileEntry(name: name, kind: .known(.file), target: .known(.none), size: 0, mtimeNanos: 0, mode: 0o100644)
        stage.showFile(FileName(folder.appending(path: "notes.txt").path), entry)
        let pane = try #require(stage.pane)
        #expect(host.told == [.following, .slid, .redraw] && stage.slide == nil && stage.wantsConnection && panel.filePane === pane && stage.paneInFront, "opened, the host was told \(host.told)")
        #expect(room.subviews == [stage.divider, panel.shadowView, panel, pane, panel.edge], "\(room.subviews)")
        host.told = []
        pane.onClose(false)
        #expect(host.told == [.following, .redraw, .keys] && stage.pane == nil && pane.superview == nil && stage.divider.isHidden && panel.filePane == nil, "closed, the host was told \(host.told)")
    }
}
