import Foundation
import SailTerminal
import SailTerminalWire

/// Items of this device to drop into a workspace: where they land (`target`: a folder, or the drops
/// folder of a session, a terminal's or a chat's), that place as a person reads it (`place`), where each item is on
/// this device, and the name each is sent under.
public struct DropRequest: Equatable, Sendable {
    public let project: String
    public let workspace: String
    public let target: FileDrop.Target
    public let place: String
    public let sources: [String]
    public let names: [FileName]

    /// Items dropped into `folder`, each under its own name.
    public init(project: String, workspace: String, folder: FileName, place: String, sources: [String]) {
        self.init(project: project, workspace: workspace, target: .folder(folder), place: place, sources: sources, names: sources.map(Self.own))
    }

    /// Items dropped or pasted into session `session`, a terminal or a chat, `taken` items having
    /// been numbered before them: each is sent as its number, a dash and its name reduced to what a
    /// shell reads as it is (``UploadName``), so two items of one name both land and nothing in a
    /// name reaches a prompt as anything but a name.
    public static func session(project: String, workspace: String, session: String, sources: [String], taken: Int) -> DropRequest {
        let names = sources.enumerated().map { FileName("\(taken + $0.offset + 1)-\(UploadName.reduce(own($0.element).shown))") }
        return DropRequest(project: project, workspace: workspace, target: .session(session), place: workspace, sources: sources, names: names)
    }

    /// A session's drop numbered again, `taken` items before it: what is sent when the folder
    /// held a name of it already.
    public func numbered(after taken: Int) -> DropRequest {
        guard case let .session(session) = target else { return self }
        return .session(project: project, workspace: workspace, session: session, sources: sources, taken: taken)
    }

    private init(project: String, workspace: String, target: FileDrop.Target, place: String, sources: [String], names: [FileName]) {
        self.project = project
        self.workspace = workspace
        self.target = target
        self.place = place
        self.sources = sources
        self.names = names
    }

    /// The name the item at `source` has on this device, as the runner takes a name.
    private static func own(_ source: String) -> FileName {
        FileName(DropWalk.sent((source as NSString).lastPathComponent))
    }

    /// The folder it lands in, when it lands in one.
    public var folder: FileName? {
        if case let .folder(folder) = target { folder } else { nil }
    }

    /// The names of its items that the folder, listed as `listed`, holds already.
    public func clashes(in listed: [FileEntry]) -> [FileName] {
        let held = Set(listed.map(\.name))
        return names.filter(held.contains)
    }

    /// What is asked before a drop whose items `clashes` are in the folder already.
    public func question(_ clashes: [FileName]) -> String {
        clashes.count == 1 ? "\(clashes[0].shown) is already in \(place)." : "\(clashes.count.formatted()) items are already in \(place)."
    }

    /// The drop of only its items named `rest`: what a drop partly in place may send again.
    func only(_ rest: [FileName]) -> DropRequest {
        let kept = zip(sources, names).filter { rest.contains($0.1) }
        return DropRequest(project: project, workspace: workspace, target: target, place: place, sources: kept.map(\.0), names: kept.map(\.1))
    }

    /// What a terminal is given to paste once its drop landed as `names` in its workspace: each
    /// stored path escaped as a shell reads it back, a space between and after, and no newline, so
    /// nothing runs. Nil for a drop into a folder, which types nothing.
    public func typed(_ names: [FileName]) -> String? {
        stored(names)?.map { ShellEscape.escape($0) + " " }.joined()
    }

    /// Where a session's drop is stored in its workspace once it landed as `names`; nil for a drop
    /// into a folder.
    public func stored(_ names: [FileName]) -> [String]? {
        guard case let .session(session) = target else { return nil }
        return names.map { "\(FileTree.workspaceHome)/\(Self.drops)/\(session)/\($0.shown)" }
    }

    /// The name each item has on this device, as a person reads it.
    public var own: [String] {
        sources.map { Self.own($0).shown }
    }

    /// How many bytes each item sends, a folder with all it holds; 0 for one this device cannot
    /// read, which its drop then says.
    public func sizes() -> [Int64] {
        sources.map { (try? DropWalk(sources: [$0]).totals().bytes) ?? 0 }
    }

    /// Where a session's drops land, under the home: the host's `DropStage.DROPS`.
    static let drops = ".sail/drops"
}

/// What a tab's status strip says of its drops: one line, and what it offers with it.
public struct DropSaid: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A drop runs, `fraction` of it held by the runner: Stop is offered.
        case copying(fraction: Double)
        case copied
        /// A drop did not land whole, in words: it stays until closed, or sent again where `again`.
        case failed(again: Bool)
    }

    public let words: String
    public let kind: Kind

    static func copying(_ request: DropRequest, _ progress: FileDrop.Progress?, waiting: Int) -> DropSaid {
        let more = waiting > 0 ? " · \(waiting.formatted()) more waiting" : ""
        guard let progress else { return DropSaid(words: "\(request.doing) to \(request.place)" + more, kind: .copying(fraction: 0)) }
        let item = min(progress.items + 1, progress.totalItems)
        let what = request.folder == nil ? request.doing : "Copying \(item.formatted()) of \(progress.totalItems.formatted())"
        let words = "\(what) to \(request.place) · \(OpenFile.amount(progress.bytes)) of \(OpenFile.amount(progress.totalBytes))"
        return DropSaid(words: words + more, kind: .copying(fraction: progress.fraction))
    }

    static func copied(_ request: DropRequest, _ progress: FileDrop.Progress?, skipped: Int) -> DropSaid {
        let links = skipped == 0 ? "" : skipped == 1 ? " · 1 link skipped" : " · \(skipped.formatted()) links skipped"
        guard request.folder == nil else {
            let count = progress.map { $0.totalItems == 1 ? " 1 item" : " \($0.totalItems.formatted()) items" } ?? ""
            return DropSaid(words: "Copied\(count) to \(request.place)" + links, kind: .copied)
        }
        let size = progress.map { " (\(OpenFile.amount($0.totalBytes)))" } ?? ""
        return DropSaid(words: "Uploaded \(request.uploaded)\(size) to \(request.place)" + links, kind: .copied)
    }

    public static func lost(_ request: DropRequest) -> DropSaid {
        let nothing = request.folder == nil ? "Nothing was uploaded." : "Nothing was added to \(request.place)."
        return DropSaid(words: "Lost \(request.workspace) for 2 minutes. \(nothing)", kind: .failed(again: true))
    }
}

extension DropRequest {
    /// What a terminal's drop is said to be doing while it runs.
    fileprivate var doing: String {
        folder == nil ? "Uploading \(count)" : "Copying"
    }

    /// What a terminal's drop is said to have uploaded: its one item by the name it has on this
    /// device, or how many.
    fileprivate var uploaded: String {
        sources.count == 1 ? own[0] : count
    }

    private var count: String {
        sources.count == 1 ? "1 file" : "\(sources.count.formatted()) files"
    }
}

/// A tab's drops, into its folders and its terminals alike: one runs at a time and the rest wait in
/// order, so one strip can say them truthfully and a terminal is given its paths in the order they
/// were dropped, each after its own upload (``onLanded``, before the next drop starts). What it says
/// (``said``) is the running drop once it has run for `quiet` (a drop into a folder that lands
/// sooner with nothing skipped says nothing: its rows appearing are its word; one into a terminal
/// always says where it went), else the oldest drop that did not land whole, which stays until it is
/// closed or sent again, else the last one landed, for `holds`. Both waits are `sleep`'s, so a test
/// owns them.
@MainActor
public final class Drops {
    public var onChange: @MainActor () -> Void = {}
    /// A drop is in place, each of its items under the name it has now.
    public var onLanded: @MainActor (DropRequest, [FileName]) -> Void = { _, _ in }

    private let start: @MainActor (DropRequest) -> FileDrop
    private let quiet: Duration
    private let holds: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private var waiting: [DropRequest] = []
    private var running: Running?
    private var failed: [(said: DropSaid, again: DropRequest?)] = []
    private var done: (said: DropSaid, run: Int)?
    private var runs = 0

    private struct Running {
        let run: Int
        let request: DropRequest
        let drop: FileDrop
        var progress: FileDrop.Progress?
        var shown = false
    }

    public init(
        quiet: Duration, holds: Duration, start: @escaping @MainActor (DropRequest) -> FileDrop,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.quiet = quiet
        self.holds = holds
        self.start = start
        self.sleep = sleep
    }

    public var said: DropSaid? {
        if let running, running.shown { return .copying(running.request, running.progress, waiting: waiting.count) }
        return failed.first?.said ?? done?.said
    }

    public func add(_ request: DropRequest) {
        waiting.append(request)
        next()
        onChange()
    }

    /// Stops the running drop; the next one waiting then runs.
    public func stop() {
        running?.drop.cancel()
    }

    /// Sends again what the failure said did not land, where it offers that.
    public func tryAgain() {
        guard let again = failed.first?.again else { return }
        failed.removeFirst()
        add(again)
    }

    /// Says `words` as a drop that was never sent: it stays until closed.
    public func refuse(_ words: String) {
        failed.append((DropSaid(words: words, kind: .failed(again: false)), nil))
        onChange()
    }

    /// The failure said is read: the next thing to say takes its place.
    public func close() {
        guard !failed.isEmpty else { return }
        failed.removeFirst()
        onChange()
    }

    /// The tab is gone: its running drop is stopped, and with none running no other starts and
    /// nothing more is said.
    public func end() {
        onChange = {}
        running?.drop.cancel()
        running = nil
    }

    private func next() {
        guard running == nil, !waiting.isEmpty else { return }
        let request = waiting.removeFirst(), drop = start(request)
        runs += 1
        let run = runs
        running = Running(run: run, request: request, drop: drop)
        Task { [sleep, quiet] in
            guard (try? await sleep(quiet)) != nil, running?.run == run else { return }
            running?.shown = true
            onChange()
        }
        Task {
            async let outcome = drop.run()
            for await progress in drop.progress where running?.run == run {
                running?.progress = progress
                if running?.shown == true { onChange() }
            }
            await ended(outcome, run)
        }
    }

    private func ended(_ outcome: FileDrop.Outcome, _ run: Int) {
        guard let ran = running, ran.run == run else { return }
        running = nil
        switch outcome {
        case let .landed(names, skipped):
            if ran.shown || skipped > 0 || ran.request.folder == nil { hold(.copied(ran.request, ran.progress, skipped: skipped), run) }
            onLanded(ran.request, names)
        case let .unflushed(names, _, message):
            failed.append((DropSaid(words: message, kind: .failed(again: false)), nil))
            onLanded(ran.request, names)
        case let .unsure(_, _, message):
            failed.append((DropSaid(words: message, kind: .failed(again: false)), nil))
        case let .partly(_, names, rest, message):
            failed.append((DropSaid(words: message, kind: .failed(again: true)), ran.request.only(rest)))
            onLanded(ran.request, names)
        case let .refused(.known(.tooLarge), message):
            failed.append((DropSaid(words: message, kind: .failed(again: false)), nil))
        case let .refused(_, message), let .failed(message):
            failed.append((DropSaid(words: message, kind: .failed(again: true)), ran.request))
        case .lost:
            failed.append((.lost(ran.request), ran.request))
        case .cancelled:
            break
        }
        next()
        onChange()
    }

    private func hold(_ said: DropSaid, _ run: Int) {
        done = (said, run)
        Task { [sleep, holds] in
            guard (try? await sleep(holds)) != nil, done?.run == run else { return }
            done = nil
            onChange()
        }
    }
}
