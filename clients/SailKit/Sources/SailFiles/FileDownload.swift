#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import SailAPI
import SailTerminal
import SailTerminalWire
import Synchronization

/// Files of a workspace to download into a folder of this device: where each is in the workspace,
/// the folder they land in, and what a run cut short holds of them, which the next run goes on from.
public struct DownloadRequest: Equatable, Sendable {
    public let project: String
    public let workspace: String
    public let paths: [FileName]
    public let folder: String
    public internal(set) var held = FileDownload.Held()

    public init(project: String, workspace: String, paths: [FileName], folder: String) {
        self.project = project
        self.workspace = workspace
        self.paths = paths
        self.folder = folder
    }

    /// The folder as a person reads it: "Downloads".
    public var place: String {
        (folder as NSString).lastPathComponent
    }

    /// The name item `index` is given on this device.
    func name(at index: Int) -> String {
        LocalName.safe(paths[index].leaf.shown)
    }

    func resuming(_ held: FileDownload.Held) -> DownloadRequest {
        var request = self
        request.held = held
        return request
    }
}

/// A name from a workspace as a name on this device. Every name a workspace gives is untrusted: it
/// becomes one path component that names nothing but a new entry of the folder it is written in.
public enum LocalName {
    /// The most bytes a name is kept to: under the 255 a filesystem takes, with room for the
    /// number a taken name is given.
    public static let most = 240
    static let unnamed = "download"

    /// `raw` as one path component: no `/`, no NUL, no other control character and none that
    /// turns the direction its text is shown in (each an underscore), no leading `~`, never empty,
    /// `.` or `..`, and at most ``most`` bytes with its extension kept.
    public static func safe(_ raw: String) -> String {
        var scalars = raw.unicodeScalars.map { $0 == "/" || $0.properties.generalCategory == .control || turns($0) ? "_" : $0 }
        if scalars.first == "~" { scalars[0] = "_" }
        let name = String(String.UnicodeScalarView(scalars))
        guard !name.isEmpty, name != ".", name != ".." else { return unnamed }
        return capped(name)
    }

    /// Whether a character turns the direction text is shown in: a name holding one is shown with
    /// another extension than the one it has. The joiners of a script or an emoji are not these.
    private static func turns(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x061C, 0x200E, 0x200F, 0x202A ... 0x202E, 0x2066 ... 0x2069: true
        default: false
        }
    }

    /// `name` as Finder numbers a copy: itself first, then "name 2", "name 3", the number before
    /// its extension.
    public static func numbered(_ name: String, _ number: Int) -> String {
        guard number > 1 else { return name }
        let (stem, kind) = split(name)
        return "\(stem) \(number)\(kind)"
    }

    /// A name's stem and its extension with the dot; a name that only starts with a dot has none.
    static func split(_ name: String) -> (stem: String, kind: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }

    private static func capped(_ name: String) -> String {
        guard name.utf8.count > most else { return name }
        var (stem, kind) = split(name)
        if kind.utf8.count > most / 2 { (stem, kind) = (name, "") }
        while stem.utf8.count + kind.utf8.count > most { stem.removeLast() }
        return stem + kind
    }
}

/// A download of files from a workspace on a runner into a folder of this device, on a files
/// connection of its own admitted by a files ticket: each file asked what it is, the folder's free
/// room checked against them all before a byte is written, then each read in ranges of ``range``
/// into a temporary file, every range's SHA-256 checked against the runner's, and placed under its
/// own name only when whole. The temporary file is never in the folder: it is in a folder of the
/// same volume the system keeps for a file being replaced and clears itself (``staging``), so
/// placing it is one step and an app that ends mid-download leaves nothing in the folder. A name
/// the folder holds is never written over: the file is placed beside it, numbered as Finder
/// numbers a copy. On a Mac it is placed marked as downloaded (``quarantine``), as a browser marks
/// one: what a workspace holds was written by agents. Stopped, it leaves nothing of the file under
/// way. Cut short, it keeps the temporary file and says what it holds (``Held``); the next run of
/// the request goes on from that byte while the file is still the one it was.
public final class FileDownload: Sendable {
    /// What a download cut short has: the files placed, their bytes, and the one under way.
    public struct Held: Equatable, Sendable {
        public internal(set) var landed: [String] = []
        var bytes: Int64 = 0
        var part: Part?
    }

    /// The file under way: its temporary file on this device, the bytes written to it, and the
    /// version the workspace's file had.
    struct Part: Equatable, Sendable {
        let temp: String
        var bytes: Int64
        let version: String
    }

    public enum Outcome: Equatable, Sendable {
        /// Every file is in the folder, at these paths.
        case downloaded([String])
        /// It stopped short, in words a person reads; `held` is what the next run goes on from, nil
        /// when another run would end the same.
        case failed(String, held: Held?)
        /// Stopped by the person: the files placed before that stay, at these paths.
        case cancelled(landed: [String])
    }

    /// The most one read asks: the runner's cap on a read.
    public static let range: Int64 = 20 * 1024 * 1024

    public let progress: AsyncStream<FileDrop.Progress>

    private let request: DownloadRequest
    private let door: Door
    private let device: Device
    private let timeout: Int
    private let range: Int64
    private let room: @Sendable (String) -> Int64?
    private let stage: @Sendable (String) throws -> String
    private let sink: AsyncStream<FileDrop.Progress>.Continuation
    private let state = Mutex(State())

    private struct State {
        var cancelled = false
        var connection: Connection?
        /// The temporary file of the file under way, which a stop removes itself.
        var temp: String?
    }

    /// Why a run stopped short, and whether another run could end otherwise.
    private struct Stopped: Error {
        let words: String
        var again = true
        /// The workspace said the file changed under the read.
        var changed = false

        /// Stopped by the person, which ``ended(_:_:)`` says in place of any words.
        static let byPerson = Stopped(words: "")
    }

    public convenience init(_ request: DownloadRequest, door: Door, on device: Device) {
        self.init(request, door: door, on: device, timeout: FilesSession.timeout, range: Self.range, room: Self.free, stage: Self.staging)
    }

    package init(
        _ request: DownloadRequest, door: Door, on device: Device, timeout: Int, range: Int64, room: @escaping @Sendable (String) -> Int64?,
        stage: @escaping @Sendable (String) throws -> String
    ) {
        self.request = request
        self.door = door
        self.device = device
        self.timeout = timeout
        self.range = range
        self.room = room
        self.stage = stage
        (progress, sink) = AsyncStream.makeStream(of: FileDrop.Progress.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// Stops the download: its connection is closed, so a wait for the runner ends at once, and
    /// the temporary file of the file under way is removed here, before this returns, so an app
    /// that quits right after leaves none; one not yet connected stops before it asks for a byte.
    /// A download whose last file is placed is downloaded.
    public func cancel() {
        let (connection, temp) = state.withLock { state in
            state.cancelled = true
            return (state.connection, state.temp)
        }
        connection?.close()
        temp.map(Self.remove)
    }

    /// Removes what a download cut short kept of the file under way, and the folder made for it
    /// once that holds nothing else.
    public static func discard(_ held: Held) {
        if let part = held.part { remove(part.temp) }
    }

    private static func remove(_ temp: String) {
        unlink(temp)
        rmdir((temp as NSString).deletingLastPathComponent)
    }

    public func run() async -> Outcome {
        defer { sink.finish() }
        if case .local = door { return .failed("The files of a workspace on \(device.this) are here already.", held: nil) }
        let entry: (address: HostAddress, token: String)
        do throws(TerminalError) {
            entry = try await door.entry(for: .files(project: request.project, workspace: request.workspace))
        } catch let .ticketRefused(refusal) {
            return ended(Stopped(words: refusal.message), request.held)
        } catch let .signIn(needed) {
            return ended(Stopped(words: needed.lines.joined(separator: " ")), request.held)
        } catch {
            return ended(lost(request.held), request.held)
        }
        return await FileDrop.onThread { self.connected(entry) }
    }

    private var cancelled: Bool {
        state.withLock { $0.cancelled }
    }

    private func connected(_ entry: (address: HostAddress, token: String)) -> Outcome {
        var held = request.held
        let connection: Connection
        do throws(TerminalError) {
            connection = try Connection.connect(to: entry.address, timeout: timeout)
            _ = try connection.admit(token: entry.token)
        } catch let .refused(refusal) {
            return ended(Stopped(words: refusal.message), held)
        } catch {
            return ended(lost(held), held)
        }
        state.withLock { $0.connection = connection }
        defer {
            state.withLock { ($0.connection, $0.temp) = (nil, nil) }
            connection.close()
        }
        do {
            try fetch(on: connection, &held)
            return .downloaded(held.landed)
        } catch {
            return ended(error, held)
        }
    }

    /// How a run that stopped short ends: stopped by the person, nothing of the file under way is
    /// left; failed with files already placed, it says how many of them all.
    private func ended(_ stopped: Stopped, _ held: Held) -> Outcome {
        guard !cancelled else {
            Self.discard(held)
            return .cancelled(landed: held.landed)
        }
        let words = held.landed.isEmpty ? stopped.words : "\(stopped.words) \(Self.count(held.landed.count, of: request.paths.count))."
        guard stopped.again else {
            Self.discard(held)
            return .failed(words, held: nil)
        }
        return .failed(words, held: held)
    }

    /// How many of a request's files are in the folder: "2 of 3 downloaded".
    static func count(_ landed: Int, of all: Int) -> String {
        "\(landed.formatted()) of \(all.formatted()) downloaded"
    }

    private func lost(_ held: Held) -> Stopped {
        let kept = held.part.map { " \(OpenFile.amount($0.bytes)) of \(request.name(at: held.landed.count)) is kept." } ?? ""
        return Stopped(words: "Lost \(request.workspace) while downloading.\(kept)")
    }

    /// Every file not yet placed: asked what it is, then read and placed, in order.
    private func fetch(on connection: Connection, _ held: inout Held) throws(Stopped) {
        let first = held.landed.count
        var entries: [(entry: FileEntry, version: String)] = []
        for index in first ..< request.paths.count {
            try send(.filesStat(id: Int32(index + 1), path: request.paths[index]), on: connection, held)
            guard case let .filesEntry(id, entry, version) = try answer(on: connection, held), id == Int32(index + 1) else { throw Stopped(words: Self.outOfTurn) }
            guard entry.kind == .known(.file) || (entry.kind == .known(.link) && entry.target == .known(.file)), entry.size >= 0 else {
                throw Stopped(words: "\(request.name(at: index)) is not a file, and only files are downloaded.", again: false)
            }
            entries.append((entry, version))
        }
        if let part = held.part, entries.first?.version != part.version || Self.size(of: part.temp) ?? -1 < part.bytes {
            Self.discard(held)
            held.part = nil
        }
        let folder = open(request.folder, O_RDONLY | O_DIRECTORY)
        guard folder >= 0, close(folder) == 0, access(request.folder, W_OK) == 0 else { throw unwritable(errno) }
        let what = request.paths.count == 1 ? request.name(at: 0) + " is" : "The \(request.paths.count.formatted()) items are"
        let rest = held.landed.isEmpty && held.part == nil ? "so nothing was downloaded" : "so the rest was not downloaded"
        guard let ahead = Self.sum(entries.map(\.entry.size)), let total = Self.sum([held.bytes, ahead]) else {
            throw Stopped(words: "\(what) more than \(device.this) can hold, \(rest).", again: false)
        }
        if let free = room(request.folder), ahead - (held.part?.bytes ?? 0) > free {
            throw Stopped(words: "\(what) \(OpenFile.amount(total)), and \(device.this) has \(OpenFile.amount(free)) free, \(rest).")
        }
        for (offset, found) in entries.enumerated() {
            let index = first + offset
            let said = { [sink, count = Int64(request.paths.count), before = held.bytes] (bytes: Int64) in
                _ = sink.yield(FileDrop.Progress(items: Int64(index), bytes: before + bytes, totalItems: count, totalBytes: total, resuming: false))
            }
            said(held.part?.bytes ?? 0)
            try one(index, found.entry, found.version, on: connection, &held, said)
        }
    }

    /// The sizes added up; nil when they are more than a number holds, which no file's size is
    /// but a workspace may say.
    static func sum(_ sizes: [Int64]) -> Int64? {
        var sum: Int64 = 0
        for size in sizes {
            let (more, over) = sum.addingReportingOverflow(size)
            guard !over else { return nil }
            sum = more
        }
        return sum
    }

    /// File `index`, read from the byte its part holds into its temporary file, then placed.
    private func one(_ index: Int, _ entry: FileEntry, _ version: String, on connection: Connection, _ held: inout Held, _ said: (Int64) -> Void) throws(Stopped) {
        let name = request.name(at: index), changed = Stopped(words: "\(name) changed while it was downloading, so it was not downloaded.")
        var part: Part
        if let kept = held.part { part = kept } else { part = try Part(temp: "\(staged())/\(UUID().uuidString).download", bytes: 0, version: version) }
        let file = try opened(part, new: held.part == nil)
        defer { close(file) }
        held.part = part
        guard ftruncate(file, off_t(part.bytes)) == 0, lseek(file, off_t(part.bytes), SEEK_SET) == off_t(part.bytes) else { throw unwritable(errno) }
        var whole = false
        repeat {
            let want = min(range, entry.size - part.bytes)
            try send(.filesRead(id: Int32(index + 1), path: request.paths[index], offset: part.bytes, length: want), on: connection, held)
            var digest = DropSeam.Digest(), got: Int64 = 0, sent: String?
            while sent == nil {
                let frame: Frame
                do throws(Stopped) {
                    frame = try answer(on: connection, held)
                } catch {
                    guard error.changed else { throw error }
                    discardPart(&held)
                    throw changed
                }
                guard case let .filesData(id, at, bytes, eof, _, hash) = frame, id == Int32(index + 1) else { throw Stopped(words: Self.outOfTurn) }
                got += Int64(bytes.count)
                guard at == version, got <= want else {
                    discardPart(&held)
                    throw changed
                }
                if let code = Self.put(bytes, in: file) { throw unwritable(code) }
                bytes.withUnsafeBytes { digest.update($0) }
                part.bytes += Int64(bytes.count)
                said(part.bytes)
                if !hash.isEmpty { (sent, whole) = (hash, eof) }
            }
            guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == sent else {
                discardPart(&held)
                throw Stopped(words: "\(name) did not arrive as \(request.workspace) sent it, so it was not downloaded.")
            }
            held.part = part
            guard whole == (part.bytes == entry.size) else {
                discardPart(&held)
                throw changed
            }
        } while !whole
        try place(file, part, as: name, entry, &held)
    }

    /// Opens the part's temporary file, a `new` one made, as one step with noting it for
    /// ``cancel()``: a stop either finds the file to remove or came first, and then none is made.
    private func opened(_ part: Part, new: Bool) throws(Stopped) -> Int32 {
        let (file, code) = state.withLock { state -> (Int32?, Int32) in
            guard !state.cancelled else { return (nil, 0) }
            state.temp = part.temp
            let file = open(part.temp, new ? O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW : O_WRONLY | O_NOFOLLOW, 0o600)
            return (file, errno)
        }
        guard let file, file >= 0 else {
            if new { Self.remove(part.temp) }
            throw file == nil ? .byPerson : unwritable(code)
        }
        return file
    }

    /// The whole file gets the permissions and the time it had, and its name: the first of the
    /// name and its numbered forms that the folder does not hold. It is linked there, not renamed:
    /// a rename writes over a name taken since it was looked for, a link refuses it, so nothing in
    /// the folder is ever replaced. Its owner can always read and write it, whatever it was in the
    /// workspace: it is the person's own file here; group and others get what this process gives a
    /// file it makes. A time this device cannot set is not why a download fails.
    private func place(_ file: Int32, _ part: Part, as name: String, _ entry: FileEntry, _ held: inout Held) throws(Stopped) {
        let second: Int64 = 1_000_000_000, nanos = (entry.mtimeNanos % second + second) % second
        let time = timespec(tv_sec: Int((entry.mtimeNanos - nanos) / second), tv_nsec: Int(nanos))
        var times = [time, time]
        futimens(file, &times)
        guard fchmod(file, mode_t(entry.mode & 0o777) & ~Self.withheld | 0o600) == 0, Self.quarantine(file) else { throw unwritable(errno) }
        var number = 1, placed = "\(request.folder)/\(name)"
        while link(part.temp, placed) != 0 {
            guard errno == EEXIST else { throw unwritable(errno) }
            number += 1
            placed = "\(request.folder)/\(LocalName.numbered(name, number))"
        }
        Self.remove(part.temp)
        held.landed.append(placed)
        held.bytes += entry.size
        held.part = nil
    }

    /// The folder a new temporary file is made in; the error of one that cannot be made is said
    /// by the errno under it.
    private func staged() throws(Stopped) -> String {
        do {
            return try stage(request.folder)
        } catch {
            throw unwritable(Self.code(of: error as NSError))
        }
    }

    /// The errno a Foundation error stands for, at whatever depth it wraps it; one that names
    /// none is an input/output error.
    static func code(of error: NSError) -> Int32 {
        if error.domain == NSPOSIXErrorDomain { return Int32(error.code) }
        if let under = error.userInfo[NSUnderlyingErrorKey] as? any Error { return code(of: under as NSError) }
        return switch CocoaError.Code(rawValue: error.code) {
        case .fileWriteNoPermission, .fileReadNoPermission: EACCES
        case .fileWriteOutOfSpace: ENOSPC
        case .fileWriteVolumeReadOnly: EROFS
        case .fileNoSuchFile, .fileReadNoSuchFile: ENOENT
        default: EIO
        }
    }

    private func discardPart(_ held: inout Held) {
        Self.discard(held)
        held.part = nil
    }

    private func send(_ frame: Frame, on connection: Connection, _ held: Held) throws(Stopped) {
        do throws(TerminalError) {
            try connection.send(frame)
        } catch {
            throw lost(held)
        }
    }

    /// The runner's next answer to what was asked; a refusal of the workspace's or the runner's is
    /// why the run stops, in its words.
    private func answer(on connection: Connection, _ held: Held) throws(Stopped) -> Frame {
        while true {
            let frame: Frame?
            do throws(TerminalError) {
                frame = try connection.next()
            } catch {
                throw lost(held)
            }
            switch frame {
            case .filesTick?: continue
            case let .filesRefused(_, kind, message)?: throw Stopped(words: message, changed: kind == .known(.changed))
            case let .refused(refusal)?: throw Stopped(words: refusal.message)
            case nil: throw lost(held)
            case let frame?: return frame
            }
        }
    }

    private func unwritable(_ code: Int32) -> Stopped {
        switch code {
        case EACCES, EPERM, EROFS: Stopped(words: Self.notAllowed(request.place, on: device))
        case ENOSPC, EDQUOT: Stopped(words: "\(device.thisAtStart) has no room left in \(request.place), so the download stopped.")
        default: Stopped(words: "Sail could not write to \(request.place) on \(device.this): \(String(cString: strerror(code))).")
        }
    }

    /// What says this device keeps Sail out of `place`, and what to do.
    static func notAllowed(_ place: String, on device: Device) -> String {
        device == .mac
            ? "Sail may not write to \(place) on \(device.this). Allow it in System Settings, under Privacy & Security, Files and Folders, then try again."
            : "Sail may not write to \(place) on \(device.this)."
    }

    private static let outOfTurn = "The runner answered the download out of turn, so it stopped."

    /// Writes the bytes; the errno of a write that failed, a write that took nothing being an
    /// input/output error.
    private static func put(_ bytes: [UInt8], in file: Int32) -> Int32? {
        var done = 0
        while done < bytes.count {
            let wrote = bytes.withUnsafeBytes { write(file, $0.baseAddress! + done, $0.count - done) }
            guard wrote > 0 else { return wrote < 0 ? errno : EIO }
            done += wrote
        }
        return nil
    }

    /// What this process withholds from a file it makes. It is read once, by setting it and
    /// setting it back: the system has no other way to ask.
    private static let withheld: mode_t = {
        let mask = umask(0)
        umask(mask)
        return mask
    }()

    /// The attribute macOS reads to ask before a downloaded file is first opened as a program.
    public static let quarantined = "com.apple.quarantine"

    /// Marks the file as downloaded by Sail now, as a browser marks one, before it has a name a
    /// person can open: flags 0081 are a download not yet allowed. Other devices have no such mark.
    private static func quarantine(_ file: Int32) -> Bool {
        #if os(macOS)
        let mark = "0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));Sail;"
        return fsetxattr(file, quarantined, mark, mark.utf8.count, 0, 0) == 0
        #else
        return true
        #endif
    }

    private static func size(of path: String) -> Int64? {
        var found = stat()
        return lstat(path, &found) == 0 && (found.st_mode & S_IFMT) == S_IFREG ? Int64(found.st_size) : nil
    }

    /// A new folder for the temporary file of a download into `folder`: the one the system makes
    /// on the folder's volume for a file being replaced, out of the folder's listing and cleared
    /// by the system; it throws the system's error when it cannot be made.
    public static let staging: @Sendable (String) throws -> String = { folder in
        try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: URL(filePath: folder), create: true).path
    }

    /// The room free in the volume of `folder`, as this device counts what a person's own files may
    /// take; nil when it cannot be told, and the download then finds out as it writes.
    public static let free: @Sendable (String) -> Int64? = { folder in
        #if canImport(Darwin)
        (try? URL(filePath: folder).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        #else
        ((try? FileManager.default.attributesOfFileSystem(forPath: folder))?[.systemFreeSize] as? NSNumber)?.int64Value
        #endif
    }
}
