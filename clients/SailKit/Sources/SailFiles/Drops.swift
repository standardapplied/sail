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
        /// A download is in its folder, at these paths of this device: showing them is offered.
        case downloaded(paths: [String])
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

    static func downloading(_ request: DownloadRequest, _ progress: FileDrop.Progress?, waiting: Int) -> DropSaid {
        let more = waiting > 0 ? " · \(waiting.formatted()) more waiting" : ""
        guard let progress else { return DropSaid(words: "Downloading from \(request.workspace)" + more, kind: .copying(fraction: 0)) }
        let what = progress.totalItems == 1 ? request.name(at: 0) : "\(min(progress.items + 1, progress.totalItems).formatted()) of \(progress.totalItems.formatted())"
        let words = "Downloading \(what) from \(request.workspace) · \(OpenFile.amount(progress.bytes)) of \(OpenFile.amount(progress.totalBytes))"
        return DropSaid(words: words + more, kind: .copying(fraction: progress.fraction))
    }

    /// A download stopped with `paths` placed before that: said with how many they are of them all.
    static func stopped(_ request: DownloadRequest, _ paths: [String]) -> DropSaid {
        DropSaid(words: "Stopped · \(FileDownload.count(paths.count, of: request.paths.count)) to \(request.place)", kind: .downloaded(paths: paths))
    }

    /// A download placed at `paths`: its one file by the name it has on this device now.
    static func downloaded(_ request: DownloadRequest, _ paths: [String]) -> DropSaid {
        let what = paths.count == 1 ? (paths[0] as NSString).lastPathComponent : "\(paths.count.formatted()) items"
        return DropSaid(words: "Downloaded \(what) to \(request.place)", kind: .downloaded(paths: paths))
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

/// A tab's drops, into its folders and its terminals alike, and its downloads from its workspace to
/// this device: one runs at a time and the rest wait in
/// order, so one strip can say them truthfully and a terminal is given its paths in the order they
/// were dropped, each after its own upload (``onLanded``, before the next drop starts). What it says
/// (``said``) is the running drop once it has run for `quiet` (a drop into a folder that lands
/// sooner with nothing skipped says nothing: its rows appearing are its word; one into a terminal
/// always says where it went, and so does a download), else the oldest drop that did not land whole, which stays until it is
/// closed or sent again, else the last one landed, for `holds`. Both waits are `sleep`'s, so a test
/// owns them.
@MainActor
public final class Drops {
    public var onChange: @MainActor () -> Void = {}
    /// A drop is in place, each of its items under the name it has now.
    public var onLanded: @MainActor (DropRequest, [FileName]) -> Void = { _, _ in }

    private let start: @MainActor (DropRequest) -> FileDrop
    private let fetch: @MainActor (DownloadRequest) -> FileDownload
    private let quiet: Duration
    private let holds: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private var waiting: [Work] = []
    private var running: Running?
    private var failed: [(said: DropSaid, again: Work?)] = []
    private var done: (said: DropSaid, run: Int)?
    private var runs = 0

    /// What waits its turn: a drop into the workspace, or a download from it.
    private enum Work {
        case drop(DropRequest)
        case download(DownloadRequest)
    }

    private struct Running {
        let run: Int
        let work: Work
        let cancel: @Sendable () -> Void
        var progress: FileDrop.Progress?
        var shown = false
    }

    public init(
        quiet: Duration, holds: Duration, start: @escaping @MainActor (DropRequest) -> FileDrop, fetch: @escaping @MainActor (DownloadRequest) -> FileDownload,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.quiet = quiet
        self.holds = holds
        self.start = start
        self.fetch = fetch
        self.sleep = sleep
    }

    public var said: DropSaid? {
        guard let running, running.shown else { return failed.first?.said ?? done?.said }
        return switch running.work {
        case let .drop(request): .copying(request, running.progress, waiting: waiting.count)
        case let .download(request): .downloading(request, running.progress, waiting: waiting.count)
        }
    }

    public func add(_ request: DropRequest) {
        add(.drop(request))
    }

    public func download(_ request: DownloadRequest) {
        add(.download(request))
    }

    private func add(_ work: Work) {
        waiting.append(work)
        next()
        onChange()
    }

    /// Stops the running drop or download; the next one waiting then runs.
    public func stop() {
        running?.cancel()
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

    /// The failure said is read: the next thing to say takes its place, and what a download kept
    /// to go on from is removed.
    public func close() {
        guard !failed.isEmpty else { return }
        Self.discard(failed.removeFirst().again)
        onChange()
    }

    private static func discard(_ work: Work?) {
        if case let .download(request) = work { FileDownload.discard(request.held) }
    }

    /// The tab is gone, or the app is: its running drop or download is stopped, what its failed
    /// downloads kept is removed, one sent again and still waiting included, and with none
    /// running no other starts and nothing more is said.
    public func end() {
        onChange = {}
        running?.cancel()
        running = nil
        (waiting + failed.compactMap(\.again)).forEach(Self.discard)
        waiting = []
        failed = []
    }

    private func next() {
        guard running == nil, !waiting.isEmpty else { return }
        let work = waiting.removeFirst()
        runs += 1
        switch work {
        case let .drop(request):
            let drop = start(request)
            run(work, cancel: drop.cancel, progress: drop.progress, outcome: drop.run) { [self] in ended($0, request, $1) }
        case let .download(request):
            let download = fetch(request)
            run(work, cancel: download.cancel, progress: download.progress, outcome: download.run) { [self] in ended($0, request, $1) }
        }
    }

    /// Runs `work` as the one running: shown once it has run for `quiet`, its progress said while
    /// shown, and `ended` told its outcome unless the tab went meanwhile; then the next one runs.
    private func run<Outcome: Sendable>(
        _ work: Work, cancel: @escaping @Sendable () -> Void, progress: AsyncStream<FileDrop.Progress>, outcome: @escaping @Sendable () async -> Outcome,
        ended: @escaping @MainActor (Outcome, Running) -> Void
    ) {
        let run = runs
        running = Running(run: run, work: work, cancel: cancel)
        Task { [sleep, quiet] in
            guard (try? await sleep(quiet)) != nil, running?.run == run else { return }
            running?.shown = true
            onChange()
        }
        Task {
            async let awaited = outcome()
            for await progress in progress where running?.run == run {
                running?.progress = progress
                if running?.shown == true { onChange() }
            }
            let result = await awaited
            guard let ran = running, ran.run == run else { return }
            running = nil
            ended(result, ran)
            next()
            onChange()
        }
    }

    private func ended(_ outcome: FileDrop.Outcome, _ request: DropRequest, _ ran: Running) {
        switch outcome {
        case let .landed(names, skipped):
            if ran.shown || skipped > 0 || request.folder == nil { hold(.copied(request, ran.progress, skipped: skipped), ran.run) }
            onLanded(request, names)
        case let .unflushed(names, _, message):
            failed.append((DropSaid(words: message, kind: .failed(again: false)), nil))
            onLanded(request, names)
        case let .unsure(_, _, message):
            failed.append((DropSaid(words: message, kind: .failed(again: false)), nil))
        case let .partly(_, names, rest, message):
            failed.append((DropSaid(words: message, kind: .failed(again: true)), .drop(request.only(rest))))
            onLanded(request, names)
        case let .refused(.known(.tooLarge), message):
            failed.append((DropSaid(words: message, kind: .failed(again: false)), nil))
        case let .refused(_, message), let .failed(message):
            failed.append((DropSaid(words: message, kind: .failed(again: true)), .drop(request)))
        case .lost:
            failed.append((.lost(request), .drop(request)))
        case .cancelled:
            break
        }
    }

    private func ended(_ outcome: FileDownload.Outcome, _ request: DownloadRequest, _ ran: Running) {
        switch outcome {
        case let .downloaded(paths):
            hold(.downloaded(request, paths), ran.run)
        case let .failed(words, held):
            failed.append((DropSaid(words: words, kind: .failed(again: held != nil)), held.map { .download(request.resuming($0)) }))
        case let .cancelled(landed):
            if !landed.isEmpty { hold(.stopped(request, landed), ran.run) }
        }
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
