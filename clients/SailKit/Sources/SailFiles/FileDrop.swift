import Foundation
import SailAPI
import SailTerminal
import SailTerminalWire
import Synchronization

/// A drop of files and folders from this device into a workspace, on a files connection of its own to
/// the workspace's runner, admitted by a files ticket: its entries and their bytes written back to
/// back in chunks of ``DropEntry/chunk``, read from disk into one buffer, so TCP alone paces it and
/// it holds a few chunks however large it is. Each file's SHA-256 goes with it, and the runner lands
/// the drop whole or not at all. A connection lost mid-drop is resumed on a new ticket from what the
/// runner holds, for up to ``resumable``; past that the runner has removed it, and nothing was
/// added. Progress is what the runner holds, in items and bytes.
///
/// A chunk is sent deflated only where that pays: while the link moves under ``slow``, for a file of
/// a kind not compressed already, and when the chunk shrinks enough (``DropSeam``).
public final class FileDrop: Sendable {
    /// Where the drop lands: a folder of the workspace, or the drops folder of one of the person's
    /// own live terminal sessions there.
    public enum Target: Equatable, Sendable {
        case folder(FileName)
        case session(String)
    }

    /// What the runner holds of the drop, of all it will hold; `resuming` while a lost connection is
    /// being made again.
    public struct Progress: Equatable, Sendable {
        public var items: Int64
        public var bytes: Int64
        public var totalItems: Int64
        public var totalBytes: Int64
        public var resuming: Bool

        /// How much of it the runner holds, from 0 to 1: by bytes, by items for a drop of none.
        public var fraction: Double {
            totalBytes > 0 ? Double(bytes) / Double(totalBytes) : Double(items) / Double(max(totalItems, 1))
        }
    }

    /// How a drop ended.
    public enum Outcome: Equatable, Sendable {
        /// Landed: each top-level item under the name it has now, and how many links and other
        /// things that are neither a file nor a folder were skipped.
        case landed(names: [FileName], skipped: Int)
        /// In place, each top-level item under the name it has now, but the workspace's disk did not
        /// finish saving it, as `message` says: landed, with a warning, never to be dropped again.
        case unflushed(names: [FileName], skipped: Int, message: String)
        /// Only part of it is in place, as `message` says, the rest not: `landed` of its top-level
        /// items, the first ones, `names` the first of them under the names they have now, and `rest`
        /// the items not in place, the only ones a later drop may send again.
        case partly(landed: Int, names: [FileName], rest: [FileName], message: String)
        /// Some of it is in place, and the rest may be, as `message` says: at least `landed` of its
        /// top-level items, the first ones, `names` the first of them under the names they have now.
        /// None of it is to be sent again.
        case unsure(landed: Int, names: [FileName], message: String)
        /// The runner refused it, in its words: nothing was added.
        case refused(kind: Open<FileRefusal>, message: String)
        /// It could not be made, in words a person reads: nothing was added.
        case failed(String)
        /// Its connection was lost for ``resumable``: the runner has removed what it held, and
        /// nothing was added.
        case lost
        case cancelled
    }

    /// How long the runner holds a drop whose connection was lost.
    public static let resumable = Duration.seconds(120)
    /// The link's rate, in bytes a second, under which a chunk is worth deflating.
    public static let slow = 40_000_000.0
    /// The name of the threads a drop writes and reads on.
    public static let threadName = "sh.standardapplied.sail.files.drop"
    /// The kinds of file whose bytes are compressed already, never deflated again.
    static let compressed: Set<String> = [
        "7z", "avif", "bz2", "dmg", "gif", "gz", "heic", "jpeg", "jpg", "m4a", "m4v", "mov", "mp3", "mp4", "pdf", "png", "tgz",
        "webp", "xz", "zip", "zst",
    ]

    public let progress: AsyncStream<Progress>

    private let project: String
    private let workspace: String
    private let door: Door
    private let target: Target
    private let device: Device
    private let walk: DropWalk
    private let timeout: Int
    private let retry: Duration
    private let alarm: Alarm
    private let now: @Sendable () -> ContinuousClock.Instant
    private let sink: AsyncStream<Progress>.Continuation
    private let state = Mutex(State())
    private let ledger = Mutex(DropLedger())

    private struct State {
        var cancelled = false
        var connection: Connection?
    }

    public convenience init(_ request: DropRequest, door: Door, on device: Device, timeout: Int = FilesSession.timeout) {
        self.init(request, door: door, on: device, timeout: timeout, retry: .seconds(1)) { try await Task.sleep(for: $0) }
    }

    package convenience init(
        _ request: DropRequest, door: Door, on device: Device, timeout: Int, retry: Duration,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }, sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.init(
            project: request.project, workspace: request.workspace, door: door, target: request.target, sources: request.sources,
            names: request.names.map(\.shown), on: device, timeout: timeout, retry: retry, now: now, sleep: sleep
        )
    }

    package init(
        project: String, workspace: String, door: Door, target: Target, sources: [String], names: [String]? = nil, on device: Device, timeout: Int,
        retry: Duration, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }, sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.project = project
        self.workspace = workspace
        self.door = door
        self.target = target
        self.device = device
        walk = DropWalk(sources: sources, names: names)
        self.timeout = timeout
        self.retry = retry
        alarm = Alarm(sleep: sleep)
        self.now = now
        (progress, sink) = AsyncStream.makeStream(of: Progress.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// Stops the drop: its connection is closed, so a write waiting on a runner that takes nothing
    /// and a wait for the runner's answer both end at once, and the runner is told on a connection
    /// of its own, so nothing of it is left. A drop already landing lands, and is said to. One
    /// stopped before the runner said it was ready ends stopped too, its transfer unknown here, so
    /// the runner forgets it as it forgets any drop not resumed.
    public func cancel() {
        let connection = state.withLock { state in
            state.cancelled = true
            return state.connection
        }
        connection?.close()
        alarm.ring()
    }

    /// The write timeout, in seconds, of the connection the drop is on now: 0 once it streams, as
    /// a workspace slow to take its bytes is the pace, not a loss; nil while it is on none.
    var sendTimeout: Int? {
        state.withLock { $0.connection?.sendTimeout }
    }

    /// Makes the drop, from walking its items to the runner's answer.
    public func run() async -> Outcome {
        defer { sink.finish() }
        let walked = await Self.onThread { [walk] in Result { try walk.totals() } }
        let totals: DropWalk.Totals
        do {
            totals = try walked.get()
        } catch let clash as DropWalk.Clash {
            return .failed("Two of the dropped items are named \(clash.name), and a folder holds one item of a name, so nothing was added.")
        } catch {
            return .failed(Self.unreadable(error, on: device))
        }
        guard totals.items > 0 else { return .failed("Nothing here can be dropped: links, and what is neither a file nor a folder, are skipped.") }
        #if LOCAL_HOST
        if case .local = door { return await Self.onThread { [self] in copyHere(totals) } }
        #endif
        let begin = DropBegin(
            folder: { if case let .folder(folder) = target { folder } else { FileName("") } }(),
            session: { if case let .session(session) = target { session } else { "" } }(),
            items: totals.items, bytes: totals.bytes, tops: totals.tops
        )
        sink.yield(Progress(items: 0, bytes: 0, totalItems: totals.items, totalBytes: totals.bytes, resuming: false))
        var transfer: String?
        var lostAt: ContinuousClock.Instant?
        var wait = retry
        while true {
            if cancelled {
                guard let transfer else { return .cancelled }
                return await cancelParked(transfer, totals: totals)
            }
            switch await attempt(begin, transfer: transfer, totals: totals) {
            case let .ended(outcome):
                return outcome
            case let .lost(why, held, served):
                guard let held else { return cancelled ? .cancelled : .failed("The drop could not be started: \(why).") }
                transfer = held
                if served || lostAt == nil {
                    lostAt = now()
                    wait = retry
                }
                guard let since = lostAt, now() - since < Self.resumable else { return .lost }
                sink.yield(ledger.withLock { $0.progress(totals, resuming: true) })
                await alarm.wait(wait)
                wait = min(wait * 2, .seconds(8))
            }
        }
    }

    private var cancelled: Bool {
        state.withLock { $0.cancelled }
    }

    /// One connection's part of the drop.
    private enum Attempt: Sendable {
        case ended(Outcome)
        /// Lost, and why: the drop's transfer once the runner staged it, and whether the runner was
        /// serving it on this connection, so the runner's 2 minutes began again at this loss.
        case lost(String, transfer: String?, served: Bool)
    }

    /// Why the writer stopped short of the drop's end.
    private enum Stop {
        case lost(String)
        case cancelled
        case unsendable(String)
    }

    /// One connection, its ticket asked first: admitted, the drop begun or resumed, every entry from
    /// where the runner stands written while a thread of its own reads the runner's answers.
    private func attempt(_ begin: DropBegin, transfer: String?, totals: DropWalk.Totals) async -> Attempt {
        let entry: (address: HostAddress, token: String)
        do throws(TerminalError) {
            entry = try await door.entry(for: .files(project: project, workspace: workspace))
        } catch let .ticketRefused(refusal) {
            return .ended(.failed(refusal.message))
        } catch let .signIn(needed) {
            return .ended(.failed(needed.lines.joined(separator: " ")))
        } catch {
            return .lost(error.description, transfer: transfer, served: false)
        }
        return await Self.onThread { self.connected(entry, begin: begin, transfer: transfer, totals: totals) }
    }

    private func connected(_ entry: (address: HostAddress, token: String), begin: DropBegin, transfer: String?, totals: DropWalk.Totals) -> Attempt {
        let connection: Connection
        do throws(TerminalError) {
            connection = try Connection.connect(to: entry.address, timeout: timeout)
            _ = try connection.admit(token: entry.token)
            try connection.send(transfer.map { .dropResume(transfer: $0) } ?? .dropBegin(begin))
        } catch let .refused(refusal) {
            return .ended(.failed(refusal.message))
        } catch {
            return .lost(error.description, transfer: transfer, served: false)
        }
        state.withLock { $0.connection = connection }
        defer {
            state.withLock { $0.connection = nil }
            connection.close()
        }
        let answer: Frame?
        do throws(TerminalError) {
            answer = try connection.next()
        } catch {
            return .lost(error.description, transfer: transfer, served: false)
        }
        let at: (entry: Int64, received: Int64)
        let staged: String
        switch answer {
        case let .dropReady(ready, _)?:
            staged = ready
            at = (0, 0)
        case let .dropProgress(entry, received)? where transfer != nil:
            staged = transfer ?? ""
            at = (entry, received)
        case let .dropLanded(names)? where transfer != nil:
            return .ended(.landed(names: names, skipped: totals.skipped))
        case let .dropInPlace(kind, landed, names, message)? where transfer != nil:
            return .ended(Self.inPlace(kind, landed: landed, names: names, message: message, totals))
        case let .filesRefused(_, kind, message)?:
            return .ended(.refused(kind: kind, message: message))
        case let .refused(refusal)?:
            return .ended(.failed(refusal.message))
        case nil:
            return .lost(TerminalError.closed.description, transfer: transfer, served: false)
        case .some:
            return .ended(.failed(Self.outOfTurn))
        }
        connection.stream()
        do throws(TerminalError) {
            try connection.paced()
        } catch {
            return .lost(error.description, transfer: staged, served: true)
        }
        let answers = Answers()
        let reader = Thread { self.read(connection, answers, totals) }
        reader.name = Self.threadName
        reader.start()
        let stop = send(from: at, on: connection, totals: totals)
        guard !cancelled else { return .lost("cancelled", transfer: staged, served: true) }
        switch stop {
        case .cancelled?:
            try? connection.send(.dropCancel)
            return .ended(.cancelled)
        case let .unsendable(why)?:
            try? connection.send(.dropCancel)
            return .ended(.failed(why))
        case .lost?, nil:
            switch answers.awaited() {
            case let .landed(names): return .ended(.landed(names: names, skipped: totals.skipped))
            case let .ended(outcome): return .ended(outcome)
            case let .lost(why): return .lost(why, transfer: staged, served: true)
            }
        }
    }

    /// The runner's answers on `connection` until its last: progress said as it comes.
    private func read(_ connection: Connection, _ answers: Answers, _ totals: DropWalk.Totals) {
        defer { connection.close() }
        while true {
            let frame: Frame?
            do throws(TerminalError) {
                frame = try connection.next()
            } catch {
                return answers.end(.lost(error.description))
            }
            switch frame {
            case let .dropProgress(entry, received)?:
                sink.yield(ledger.withLock { ledger in
                    ledger.held(entry: entry, received: received)
                    return ledger.progress(totals, resuming: false)
                })
            case let .dropLanded(names)?:
                sink.yield(Progress(items: totals.items, bytes: totals.bytes, totalItems: totals.items, totalBytes: totals.bytes, resuming: false))
                return answers.end(.landed(names))
            case let .dropInPlace(kind, landed, names, message)?:
                return answers.end(.ended(Self.inPlace(kind, landed: landed, names: names, message: message, totals)))
            case let .filesRefused(_, kind, message)?:
                return answers.end(.ended(.refused(kind: kind, message: message)))
            case let .refused(refusal)?:
                return answers.end(.ended(.failed(refusal.message)))
            case nil:
                return answers.end(.lost(TerminalError.closed.description))
            case .some:
                return answers.end(.ended(.failed(Self.outOfTurn)))
            }
        }
    }

    /// Writes every entry from `at` on, then the drop's end: nil once all are sent, else why it
    /// stopped. The entries before `at` are walked past, and the bytes of the one `at` names that the
    /// runner holds are read again for its digest, not sent.
    private func send(from at: (entry: Int64, received: Int64), on connection: Connection, totals: DropWalk.Totals) -> Stop? {
        var index: Int64 = 0
        var before: Int64 = 0
        var stop: Stop?
        var buffer = [UInt8](repeating: 0, count: DropEntry.chunk)
        do {
            try walk.walk { item in
                let entry = item.entry
                if index < at.entry {
                    index += 1
                    before += entry.size
                    return true
                }
                if index == at.entry { ledger.withLock { $0.resume(entry: at.entry, bytes: before) } }
                guard !cancelled else {
                    stop = .cancelled
                    return false
                }
                guard index < totals.items, before + entry.size <= totals.bytes else {
                    stop = .unsendable(Self.changed)
                    return false
                }
                stop = sendEntry(item, skipping: index == at.entry ? at.received : 0, through: &buffer, on: connection)
                guard stop == nil else { return false }
                index += 1
                before += entry.size
                ledger.withLock { $0.sent(entry: index, bytes: before) }
                return true
            }
        } catch {
            return .unsendable(Self.unreadable(error, on: device))
        }
        if let stop { return stop }
        guard index == totals.items, before == totals.bytes else { return .unsendable(Self.changed) }
        do throws(TerminalError) {
            try connection.send(.dropEnd)
        } catch {
            return .lost(error.description)
        }
        return nil
    }

    /// Sends one entry and, for a file, its bytes past `skipping` and its digest.
    private func sendEntry(_ item: DropWalk.Item, skipping: Int64, through buffer: inout [UInt8], on connection: Connection) -> Stop? {
        do throws(TerminalError) {
            try connection.send(.dropEntry(item.entry))
            guard !item.entry.folder else { return nil }
            let reader: DropReader
            do throws(DropReader.Refusal) {
                reader = try DropReader.opened(item)
            } catch {
                return .unsendable(Self.unreadable(item.entry.path, error, on: device))
            }
            let squeezable = !Self.compressed.contains((item.local as NSString).pathExtension.lowercased())
            var digest = DropSeam.Digest()
            var offset: Int64 = 0
            while offset < item.entry.size {
                let edge = offset < skipping ? skipping : item.entry.size
                let want = Int(min(Int64(DropEntry.chunk), edge - offset))
                guard reader.read(into: &buffer, count: want) == want else { return .unsendable(Self.changedFile(item.entry.path)) }
                let deflated = buffer.withUnsafeBytes { bytes -> [UInt8]? in
                    let chunk = UnsafeRawBufferPointer(rebasing: bytes[..<want])
                    digest.update(chunk)
                    guard offset >= skipping, squeezable, ledger.withLock({ $0.slow }) else { return nil }
                    return DropSeam.deflated(chunk)
                }
                if offset >= skipping {
                    guard !cancelled else { return .cancelled }
                    ledger.withLock { $0.wire(deflated?.count ?? want, of: want) }
                    try connection.send(.dropBytes(deflated: deflated != nil, bytes: deflated ?? (want == buffer.count ? buffer : Array(buffer[..<want]))))
                }
                offset += Int64(want)
            }
            guard reader.unchanged() else { return .unsendable(Self.changedFile(item.entry.path)) }
            try connection.send(.dropFileEnd(sha256: digest.finalize()))
            return nil
        } catch {
            return .lost(error.description)
        }
    }

    /// Ends drop `transfer` on a connection of its own, as far as the runner can be reached now: how
    /// it truly ended when the runner ended it first (landed, in place, or refused), else cancelled.
    private func cancelParked(_ transfer: String, totals: DropWalk.Totals) async -> Outcome {
        guard let entry = try? await door.entry(for: .files(project: project, workspace: workspace)) else { return .cancelled }
        return await Self.onThread { [timeout] () -> Outcome in
            guard let connection = try? Connection.connect(to: entry.address, timeout: timeout) else { return .cancelled }
            defer { connection.close() }
            guard (try? connection.admit(token: entry.token)) != nil, (try? connection.send(.dropResume(transfer: transfer))) != nil else { return .cancelled }
            let answer: Frame? = (try? connection.next()) ?? nil
            switch answer {
            case let .dropLanded(names)?:
                return .landed(names: names, skipped: totals.skipped)
            case let .dropInPlace(kind, landed, names, message)?:
                return Self.inPlace(kind, landed: landed, names: names, message: message, totals)
            case let .filesRefused(_, kind, message)?:
                return .refused(kind: kind, message: message)
            case .dropProgress?:
                try? connection.send(.dropCancel)
                return .cancelled
            default:
                return .cancelled
            }
        }
    }

    /// What an answer that some of the drop is in place says: in place but not saved, only part, or
    /// some and maybe more, as any other kind is read, so nothing is offered to be sent again unless
    /// the runner said the rest was not added.
    static func inPlace(
        _ kind: FileRefusal, landed: Int64, names: [FileName], message: String, _ totals: DropWalk.Totals
    ) -> Outcome {
        switch kind {
        case .unflushed: .unflushed(names: names, skipped: totals.skipped, message: message)
        case .partly: .partly(landed: Int(landed), names: names, rest: Array(totals.tops.dropFirst(Int(landed))), message: message)
        default: .unsure(landed: Int(landed), names: names, message: message)
        }
    }

    #if LOCAL_HOST
    /// A drop into a folder of this device's own, copied here with no connection: each top-level file or folder copied beside its
    /// place under a temporary name a listing hides (``LocalDisk/isTemporary(_:)``), then moved into place under its own, or, where
    /// the folder holds that name, the next free one numbered as Finder numbers it (Keep Both); an item copied is in place whole or
    /// not at all; a top-level link or anything else is skipped, as the walk counts it, and a folder is never dropped into itself.
    /// Items copied before a failure or a stop stay, said as part of the drop.
    private func copyHere(_ totals: DropWalk.Totals) -> Outcome {
        guard case let .folder(folder) = target else { return .failed("A terminal of \(device.this) takes its files by their paths, so nothing was added.") }
        let files = FileManager.default
        let sources = zip(walk.sources, walk.names).filter { source, _ in
            let kind = (try? files.attributesOfItem(atPath: source))?[.type] as? FileAttributeType
            return kind == .typeRegular || kind == .typeDirectory
        }
        if let inside = sources.first(where: { folder.shown == $0.0 || folder.shown.hasPrefix($0.0 + "/") }) {
            return .failed("\(inside.1) cannot be dropped into itself, so nothing was added.")
        }
        var landed: [FileName] = []
        for (index, (source, name)) in sources.enumerated() {
            if cancelled { return landed.isEmpty ? .cancelled : .partly(landed: landed.count, names: landed, rest: sources[index...].map { FileName($0.1) }, message: "The drop was stopped.") }
            let free = (1...).lazy.map { LocalName.numbered(name, $0) }.first { !files.fileExists(atPath: folder.shown + "/" + $0) } ?? name
            let hidden = folder.shown + "/" + String(decoding: LocalDisk.temporaryName(), as: UTF8.self)
            do {
                try files.copyItem(atPath: source, toPath: hidden)
                try files.moveItem(atPath: hidden, toPath: folder.shown + "/" + free)
            } catch {
                try? files.removeItem(atPath: hidden)
                let said = "\(name) could not be copied into \(folder.shown): \(error.localizedDescription)"
                return landed.isEmpty ? .failed(said) : .partly(landed: landed.count, names: landed, rest: sources[index...].map { FileName($0.1) }, message: said)
            }
            landed.append(FileName(free))
            let part = Double(landed.count) / Double(sources.count)
            sink.yield(Progress(items: Int64(landed.count), bytes: Int64(part * Double(totals.bytes)), totalItems: Int64(sources.count), totalBytes: totals.bytes, resuming: false))
        }
        return .landed(names: landed, skipped: totals.skipped)
    }
    #endif

    private static let changed = "The files changed while they were dropped, so nothing was added; drop them again."
    private static let outOfTurn = "The runner answered the drop out of turn, so nothing was added."

    /// What says `path` was refused as `refusal` on `device`.
    static func unreadable(_ path: FileName, _ refusal: DropReader.Refusal, on device: Device) -> String {
        switch refusal {
        case .unreadable: "\(path.shown) could not be read on \(device.this), so nothing was added."
        case .notDownloaded: "\(path.shown) is in iCloud but not on \(device.this) yet, so nothing was added; download it, then drop again."
        case .changed: changedFile(path)
        }
    }

    private static func changedFile(_ path: FileName) -> String {
        "\(path.shown) changed while it was dropped, so nothing was added; drop it again."
    }

    /// What says the walk or a read could not read the items on `device`, by name when it knows one.
    static func unreadable(_ error: any Error, on device: Device) -> String {
        (error as? DropWalk.Unreadable).map { unreadable($0.path, $0.refusal, on: device) } ?? "The items could not be read on \(device.this), so nothing was added."
    }

    /// What `work` answers, run on a thread of its own, as every blocking exchange with a runner is.
    static func onThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { answer in
            let thread = Thread { answer.resume(returning: work()) }
            thread.name = threadName
            thread.start()
        }
    }
}

/// What a drop's reader ends with, waited for by its writer.
private final class Answers: Sendable {
    enum Answer: Sendable {
        case landed([FileName])
        case ended(FileDrop.Outcome)
        case lost(String)
    }

    private let answer = Mutex<Answer?>(nil)
    private let done = DispatchSemaphore(value: 0)

    func end(_ ended: Answer) {
        answer.withLock { $0 = ended }
        done.signal()
    }

    func awaited() -> Answer {
        done.wait()
        return answer.withLock { $0 ?? .lost(TerminalError.closed.description) }
    }
}

/// What the runner holds of a drop, from its progress and what was sent: each entry's end as its
/// writer sent it, kept only until the runner says it holds it; and the link's rate, from how fast
/// the runner's bytes rise and how many of them went deflated.
struct DropLedger {
    private var ends: [(entry: Int64, bytes: Int64)] = []
    private var head = 0
    private var entry: Int64 = 0
    private var base: Int64 = 0
    private var received: Int64 = 0
    private var wire = 0.0
    private var raw = 0.0
    private var measured: (at: ContinuousClock.Instant, bytes: Int64)?
    private var rate: Double?

    /// Whether the link moves under ``FileDrop/slow``, once it was measured.
    var slow: Bool {
        rate.map { $0 < FileDrop.slow } ?? false
    }

    /// The writer sent the end of the entry before `entry`, `bytes` sent by then.
    mutating func sent(entry: Int64, bytes: Int64) {
        ends.append((entry, bytes))
    }

    /// The writer counts `count` bytes on the wire for `of` bytes of files.
    mutating func wire(_ count: Int, of: Int) {
        wire += Double(count)
        raw += Double(of)
    }

    /// A resumed drop goes on at `entry`, `bytes` of files before it.
    mutating func resume(entry: Int64, bytes: Int64) {
        ends = []
        head = 0
        self.entry = entry
        base = bytes
        received = 0
        measured = nil
    }

    /// The runner holds `entry` whole entries and `received` bytes of the next.
    mutating func held(entry: Int64, received: Int64) {
        while head < ends.count, ends[head].entry <= entry {
            base = ends[head].bytes
            head += 1
        }
        if head > 1024 {
            ends.removeFirst(head)
            head = 0
        }
        self.entry = entry
        self.received = received
        let now = ContinuousClock.now, bytes = base + received
        if let measured, now - measured.at >= .milliseconds(250) {
            let seconds = Double((now - measured.at).components.attoseconds) / 1e18 + Double((now - measured.at).components.seconds)
            rate = Double(bytes - measured.bytes) / seconds * (raw > 0 ? wire / raw : 1)
            self.measured = (now, bytes)
        } else if measured == nil {
            measured = (now, bytes)
        }
    }

    func progress(_ totals: DropWalk.Totals, resuming: Bool) -> FileDrop.Progress {
        FileDrop.Progress(items: entry, bytes: base + received, totalItems: totals.items, totalBytes: totals.bytes, resuming: resuming)
    }
}
