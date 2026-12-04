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

/// What a toast says of one piece of a tab's work, a drop or a download: what is happening
/// (`words`), how far or where to (`detail`), and what it offers with it.
public struct DropSaid: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// It runs, `fraction` of it held by the runner or by this device: Stop is offered.
        case copying(fraction: Double)
        case copied
        /// A download is in its folder, at these paths of this device: showing them is offered.
        case downloaded(paths: [String])
        /// It did not land whole, in words: it stays until closed, or sent again where `again`.
        case failed(again: Bool)
    }

    public let words: String
    public let detail: String?
    public let kind: Kind

    public init(words: String, detail: String? = nil, kind: Kind) {
        self.words = words
        self.detail = detail
        self.kind = kind
    }

    /// Both its lines as one: what a place with one line says.
    public var sentence: String {
        [words, detail].compactMap(\.self).joined(separator: " ")
    }

    /// How far, then how many more wait behind it.
    private static func far(_ amount: String?, waiting: Int) -> String? {
        let parts = [amount, waiting > 0 ? "\(waiting.formatted()) more waiting" : nil].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func amount(_ progress: FileDrop.Progress) -> String {
        "\(OpenFile.amount(progress.bytes)) of \(OpenFile.amount(progress.totalBytes))"
    }

    static func copying(_ request: DropRequest, _ progress: FileDrop.Progress?, waiting: Int) -> DropSaid {
        guard let progress else { return DropSaid(words: "\(request.doing) to \(request.place)", detail: far(nil, waiting: waiting), kind: .copying(fraction: 0)) }
        let item = min(progress.items + 1, progress.totalItems)
        let what = request.folder == nil ? request.doing : "Copying \(item.formatted()) of \(progress.totalItems.formatted())"
        return DropSaid(words: "\(what) to \(request.place)", detail: far(amount(progress), waiting: waiting), kind: .copying(fraction: progress.fraction))
    }

    static func copied(_ request: DropRequest, _ progress: FileDrop.Progress?, skipped: Int) -> DropSaid {
        let links = skipped == 0 ? "" : skipped == 1 ? " · 1 link skipped" : " · \(skipped.formatted()) links skipped"
        guard request.folder == nil else {
            let count = progress.map { $0.totalItems == 1 ? " 1 item" : " \($0.totalItems.formatted()) items" } ?? ""
            return DropSaid(words: "Copied\(count)", detail: "to \(request.place)" + links, kind: .copied)
        }
        let size = progress.map { " (\(OpenFile.amount($0.totalBytes)))" } ?? ""
        return DropSaid(words: "Uploaded \(request.uploaded)\(size)", detail: "to \(request.place)" + links, kind: .copied)
    }

    static func downloading(_ request: DownloadRequest, _ progress: FileDrop.Progress?, waiting: Int) -> DropSaid {
        guard let progress else { return DropSaid(words: "Downloading from \(request.workspace)", detail: far(nil, waiting: waiting), kind: .copying(fraction: 0)) }
        let what = progress.totalItems == 1 ? request.name(at: 0) : "\(min(progress.items + 1, progress.totalItems).formatted()) of \(progress.totalItems.formatted())"
        return DropSaid(words: "Downloading \(what) from \(request.workspace)", detail: far(amount(progress), waiting: waiting), kind: .copying(fraction: progress.fraction))
    }

    /// A download stopped with `paths` placed before that: said with how many they are of them all.
    static func stopped(_ request: DownloadRequest, _ paths: [String]) -> DropSaid {
        DropSaid(words: "Stopped", detail: "\(FileDownload.count(paths.count, of: request.paths.count)) to \(request.place)", kind: .downloaded(paths: paths))
    }

    /// A download placed at `paths`: its one file by the name it has on this device now.
    static func downloaded(_ request: DownloadRequest, _ paths: [String]) -> DropSaid {
        let what = paths.count == 1 ? (paths[0] as NSString).lastPathComponent : "\(paths.count.formatted()) items"
        return DropSaid(words: "Downloaded \(what)", detail: "to \(request.place)", kind: .downloaded(paths: paths))
    }

    public static func lost(_ request: DropRequest) -> DropSaid {
        let nothing = request.folder == nil ? "Nothing was uploaded." : "Nothing was added to \(request.place)."
        return DropSaid(words: "Lost \(request.workspace) for 2 minutes.", detail: nothing, kind: .failed(again: true))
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

/// A tab's work for the person, each piece a job said by one toast: its drops, into its folders
/// and its terminals alike, and its downloads from its workspace to this device. One drop runs at
/// a time and one download beside it, the rest of each waiting in order, so a terminal is given
/// its paths in the order they were dropped, each after its own upload (``onLanded``, before the
/// next drop starts). Its jobs (``jobs``), oldest first: one running once it has run for `quiet`
/// (a drop into a folder that lands sooner with nothing skipped says nothing: its rows appearing
/// are its word; one into a terminal always says where it went, and so does a download), then as
/// the same job what came of it, which stays until it is closed (``close(_:)``: by the person, or
/// by whoever shows a result once it has been read) or, a failure that offers it, sent again as a
/// new job. The wait is `sleep`'s, so a test owns it.
@MainActor
public final class Drops {
    public struct Job: Equatable, Sendable {
        public let id: Int
        public let said: DropSaid
    }

    public var onChange: @MainActor () -> Void = {}
    /// A drop is in place, each of its items under the name it has now.
    public var onLanded: @MainActor (DropRequest, [FileName]) -> Void = { _, _ in }

    private let start: @MainActor (DropRequest) -> FileDrop
    private let fetch: @MainActor (DownloadRequest) -> FileDownload
    private let quiet: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private var waiting: [Work] = []
    private var running: [Running] = []
    private var ended: [Ended] = []
    private var made = 0

    /// What waits its turn: a drop into the workspace, or a download from it.
    private enum Work {
        case drop(DropRequest)
        case download(DownloadRequest)

        var down: Bool {
            if case .download = self { true } else { false }
        }
    }

    private struct Running {
        let id: Int
        let work: Work
        let cancel: @Sendable () -> Void
        var progress: FileDrop.Progress?
        var shown = false
    }

    /// What came of a job: said until closed, with what Try Again sends where it is offered.
    private struct Ended {
        let id: Int
        let said: DropSaid
        var again: Work?
    }

    public init(
        quiet: Duration, start: @escaping @MainActor (DropRequest) -> FileDrop, fetch: @escaping @MainActor (DownloadRequest) -> FileDownload,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.quiet = quiet
        self.start = start
        self.fetch = fetch
        self.sleep = sleep
    }

    public var jobs: [Job] {
        let under = running.filter(\.shown).map { ran in
            let behind = waiting.count { $0.down == ran.work.down }
            return switch ran.work {
            case let .drop(request): Job(id: ran.id, said: .copying(request, ran.progress, waiting: behind))
            case let .download(request): Job(id: ran.id, said: .downloading(request, ran.progress, waiting: behind))
            }
        }
        return (under + ended.map { Job(id: $0.id, said: $0.said) }).sorted { $0.id < $1.id }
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

    /// Stops job `id` while it runs; the next one waiting its way then runs.
    public func stop(_ id: Int) {
        running.first { $0.id == id }?.cancel()
    }

    /// Sends again, as a new job, what failure `id` said did not land, where it offers that.
    public func tryAgain(_ id: Int) {
        guard let index = ended.firstIndex(where: { $0.id == id }), let again = ended[index].again else { return }
        ended.remove(at: index)
        add(again)
    }

    /// Says `words` as a drop that was never sent: it stays until closed.
    public func refuse(_ words: String) {
        made += 1
        end(made, DropSaid(words: words, kind: .failed(again: false)))
        onChange()
    }

    /// What came of job `id` is read: it is said no more, and what a download kept to go on from
    /// is removed.
    public func close(_ id: Int) {
        guard let index = ended.firstIndex(where: { $0.id == id }) else { return }
        Self.discard(ended.remove(at: index).again)
        onChange()
    }

    private static func discard(_ work: Work?) {
        if case let .download(request) = work { FileDownload.discard(request.held) }
    }

    /// The tab is gone, or the app is: what runs is stopped, what its failed downloads kept is
    /// removed, one sent again and still waiting included, and with none running no other starts
    /// and nothing more is said.
    public func end() {
        onChange = {}
        running.forEach { $0.cancel() }
        running = []
        (waiting + ended.compactMap(\.again)).forEach(Self.discard)
        waiting = []
        ended = []
    }

    /// The first drop waiting runs unless one does, and the first download unless one does.
    private func next() {
        for down in [false, true] where !running.contains(where: { $0.work.down == down }) {
            guard let index = waiting.firstIndex(where: { $0.down == down }) else { continue }
            let work = waiting.remove(at: index)
            made += 1
            switch work {
            case let .drop(request):
                let drop = start(request)
                run(work, cancel: drop.cancel, progress: drop.progress, outcome: drop.run) { [self] in ended($0, request, $1) }
            case let .download(request):
                let download = fetch(request)
                run(work, cancel: download.cancel, progress: download.progress, outcome: download.run) { [self] in ended($0, request, $1) }
            }
        }
    }

    private func at(_ id: Int) -> Int? {
        running.firstIndex { $0.id == id }
    }

    /// Runs `work` as a job: shown once it has run for `quiet`, its progress said while shown,
    /// and `ended` told its outcome unless the tab went meanwhile; then the next one its way runs.
    private func run<Outcome: Sendable>(
        _ work: Work, cancel: @escaping @Sendable () -> Void, progress: AsyncStream<FileDrop.Progress>, outcome: @escaping @Sendable () async -> Outcome,
        ended: @escaping @MainActor (Outcome, Running) -> Void
    ) {
        let id = made
        running.append(Running(id: id, work: work, cancel: cancel))
        Task { [sleep, quiet] in
            guard (try? await sleep(quiet)) != nil, let index = at(id) else { return }
            running[index].shown = true
            onChange()
        }
        Task {
            async let awaited = outcome()
            for await progress in progress {
                guard let index = at(id) else { continue }
                running[index].progress = progress
                if running[index].shown { onChange() }
            }
            let result = await awaited
            guard let index = at(id) else { return }
            ended(result, running.remove(at: index))
            next()
            onChange()
        }
    }

    private func end(_ id: Int, _ said: DropSaid, again: Work? = nil) {
        ended.append(Ended(id: id, said: said, again: again))
    }

    private func ended(_ outcome: FileDrop.Outcome, _ request: DropRequest, _ ran: Running) {
        switch outcome {
        case let .landed(names, skipped):
            if ran.shown || skipped > 0 || request.folder == nil { end(ran.id, .copied(request, ran.progress, skipped: skipped)) }
            onLanded(request, names)
        case let .unflushed(names, _, message):
            end(ran.id, DropSaid(words: message, kind: .failed(again: false)))
            onLanded(request, names)
        case let .unsure(_, _, message), let .refused(.known(.tooLarge), message):
            end(ran.id, DropSaid(words: message, kind: .failed(again: false)))
        case let .partly(_, names, rest, message):
            end(ran.id, DropSaid(words: message, kind: .failed(again: true)), again: .drop(request.only(rest)))
            onLanded(request, names)
        case let .refused(_, message), let .failed(message):
            end(ran.id, DropSaid(words: message, kind: .failed(again: true)), again: .drop(request))
        case .lost:
            end(ran.id, .lost(request), again: .drop(request))
        case .cancelled:
            break
        }
    }

    private func ended(_ outcome: FileDownload.Outcome, _ request: DownloadRequest, _ ran: Running) {
        switch outcome {
        case let .downloaded(paths):
            end(ran.id, .downloaded(request, paths))
        case let .failed(words, held):
            end(ran.id, DropSaid(words: words, kind: .failed(again: held != nil)), again: held.map { .download(request.resuming($0)) })
        case let .cancelled(landed):
            if !landed.isEmpty { end(ran.id, .stopped(request, landed)) }
        }
    }
}
