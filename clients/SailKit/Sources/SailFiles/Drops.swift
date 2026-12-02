import Foundation
import SailTerminalWire

/// Items of this device to drop into a folder of a workspace: the folder as the runner knows it and
/// as a person reads it (`place`), and where each item is on this device.
public struct DropRequest: Equatable, Sendable {
    public let project: String
    public let workspace: String
    public let folder: FileName
    public let place: String
    public let sources: [String]

    public init(project: String, workspace: String, folder: FileName, place: String, sources: [String]) {
        self.project = project
        self.workspace = workspace
        self.folder = folder
        self.place = place
        self.sources = sources
    }

    /// The name the runner is told for the item at `source`.
    private static func name(of source: String) -> FileName {
        FileName(DropWalk.sent((source as NSString).lastPathComponent))
    }

    /// The names of its items that the folder, listed as `listed`, holds already.
    public func clashes(in listed: [FileEntry]) -> [FileName] {
        let held = Set(listed.map(\.name))
        return sources.map(Self.name).filter(held.contains)
    }

    /// What is asked before a drop whose items `clashes` are in the folder already.
    public func question(_ clashes: [FileName]) -> String {
        clashes.count == 1 ? "\(clashes[0].shown) is already in \(place)." : "\(clashes.count.formatted()) items are already in \(place)."
    }

    /// The drop of only its items named `rest`: what a drop partly in place may send again.
    func only(_ rest: [FileName]) -> DropRequest {
        DropRequest(project: project, workspace: workspace, folder: folder, place: place, sources: sources.filter { rest.contains(Self.name(of: $0)) })
    }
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

    static func copying(_ progress: FileDrop.Progress?, to place: String, waiting: Int) -> DropSaid {
        let more = waiting > 0 ? " · \(waiting.formatted()) more waiting" : ""
        guard let progress else { return DropSaid(words: "Copying to \(place)" + more, kind: .copying(fraction: 0)) }
        let item = min(progress.items + 1, progress.totalItems)
        let words = "Copying \(item.formatted()) of \(progress.totalItems.formatted()) to \(place) · \(OpenFile.amount(progress.bytes)) of \(OpenFile.amount(progress.totalBytes))"
        let fraction = progress.totalBytes > 0 ? Double(progress.bytes) / Double(progress.totalBytes) : Double(progress.items) / Double(max(progress.totalItems, 1))
        return DropSaid(words: words + more, kind: .copying(fraction: fraction))
    }

    static func copied(_ items: Int64?, to place: String, skipped: Int) -> DropSaid {
        let count = items.map { $0 == 1 ? " 1 item" : " \($0.formatted()) items" } ?? ""
        let links = skipped == 0 ? "" : skipped == 1 ? " · 1 link skipped" : " · \(skipped.formatted()) links skipped"
        return DropSaid(words: "Copied\(count) to \(place)" + links, kind: .copied)
    }
}

/// A tab's drops: one runs at a time and the rest wait in order, so one strip can say them
/// truthfully. What it says (``said``) is the running drop once it has run for `quiet` (a drop that
/// lands sooner with nothing skipped says nothing: its rows appearing are its word), else the oldest
/// drop that did not land whole, which stays until it is closed or sent again, else the last one
/// landed, for `holds`. Both waits are `sleep`'s, so a test owns them.
@MainActor
public final class Drops {
    public var onChange: @MainActor () -> Void = {}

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
        if let running, running.shown { return .copying(running.progress, to: running.request.place, waiting: waiting.count) }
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
        case let .landed(_, skipped):
            if ran.shown || skipped > 0 { hold(.copied(ran.progress?.totalItems, to: ran.request.place, skipped: skipped), run) }
        case let .unflushed(_, _, message), let .unsure(_, _, message):
            failed.append((DropSaid(words: message, kind: .failed(again: false)), nil))
        case let .partly(_, _, rest, message):
            failed.append((DropSaid(words: message, kind: .failed(again: true)), ran.request.only(rest)))
        case let .refused(_, message), let .failed(message):
            failed.append((DropSaid(words: message, kind: .failed(again: true)), ran.request))
        case .lost:
            let words = "Lost \(ran.request.workspace) for 2 minutes. Nothing was added to \(ran.request.place)."
            failed.append((DropSaid(words: words, kind: .failed(again: true)), ran.request))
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
