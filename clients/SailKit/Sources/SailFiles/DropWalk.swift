#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import SailTerminalWire

/// The items of a drop as this device holds them, walked depth-first, as the runner takes a tree: each
/// top-level item, and a folder's entries right after it, in byte order. A link is skipped and
/// counted, never followed; so is anything that is neither a file nor a folder; a `.DS_Store` is
/// never sent; every name is sent NFC, a top-level item under the name it was given (``names``). The
/// walk is made again for each pass (the totals, the
/// stream, a resume) rather than held, so a drop holds one folder's names at a time however many
/// items it has.
struct DropWalk: Sendable {
    /// One entry: where it is read on this device, how the runner is told of it, whether it is a
    /// top-level item, and whether the walk's own `lstat` found it a placeholder
    /// iCloud has yet to download, which is refused by name and never opened, as opening one
    /// downloads it.
    struct Item {
        let local: String
        let entry: DropEntry
        let top: Bool
        let placeholder: Bool
    }

    /// What a whole walk found: its entries and bytes, what it skipped, and its top-level items.
    struct Totals: Equatable {
        var items: Int64 = 0
        var bytes: Int64 = 0
        var skipped = 0
        var tops: [FileName] = []
    }

    /// An item this device could not read as the walk found it, a folder it could not list among them,
    /// so the drop cannot be whole.
    struct Unreadable: Error {
        let path: FileName
        var refusal: DropReader.Refusal = .unreadable
    }

    /// Two top-level items of one name, which one folder cannot hold.
    struct Clash: Error {
        let name: String
    }

    let sources: [String]
    /// The name each of ``sources`` is sent under: its own on this device unless another was given.
    let names: [String]

    init(sources: [String], names: [String]? = nil) {
        self.sources = sources
        self.names = names ?? sources.map { Self.sent(($0 as NSString).lastPathComponent) }
    }

    /// Every entry in order, `visit` asked of each until it answers false: how many were skipped.
    @discardableResult
    func walk(_ visit: (Item) throws -> Bool) throws -> Int {
        var skipped = 0
        for (source, name) in zip(sources, names) {
            guard try walk(source, as: name, top: true, skipped: &skipped, visit) else { break }
        }
        return skipped
    }

    /// The whole walk's totals: refused when two top-level items have one name, or a file cannot be
    /// read as it was found, each file opened once and closed (a placeholder never), so the drop
    /// fails before its first byte rather than after the ones before it.
    func totals() throws -> Totals {
        var totals = Totals()
        var named = Set<String>()
        totals.skipped = try walk { item in
            if !item.entry.folder {
                do throws(DropReader.Refusal) {
                    _ = try DropReader.opened(item)
                } catch {
                    throw Unreadable(path: item.entry.path, refusal: error)
                }
            }
            totals.items += 1
            totals.bytes += item.entry.size
            if item.top {
                guard named.insert(item.entry.path.shown).inserted else { throw Clash(name: item.entry.path.shown) }
                totals.tops.append(item.entry.path)
            }
            return true
        }
        return totals
    }

    private func walk(_ local: String, as path: String, top: Bool, skipped: inout Int, _ visit: (Item) throws -> Bool) throws -> Bool {
        var status = stat()
        let kind = lstat(local, &status) == 0 ? status.st_mode & S_IFMT : 0
        guard kind == S_IFREG || kind == S_IFDIR else {
            skipped += 1
            return true
        }
        let folder = kind == S_IFDIR
        let entry = DropEntry(
            path: FileName(path), folder: folder, executable: !folder && status.st_mode & S_IXUSR != 0,
            mtimeSeconds: Int64(Self.mtime(status)), size: folder ? 0 : Int64(status.st_size)
        )
        guard try visit(Item(local: local, entry: entry, top: top, placeholder: DropReader.isPlaceholder(status))) else { return false }
        guard folder else { return true }
        guard let listed = try? FileManager.default.contentsOfDirectory(atPath: local) else { throw Unreadable(path: entry.path) }
        for name in listed.filter({ $0 != ".DS_Store" }).sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            guard try walk(local + "/" + name, as: path + "/" + Self.sent(name), top: false, skipped: &skipped, visit) else { return false }
        }
        return true
    }

    /// A name as the runner takes it: NFC, as macOS may hold it decomposed.
    static func sent(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
    }

    private static func mtime(_ status: stat) -> Int {
        #if canImport(Darwin)
        status.st_mtimespec.tv_sec
        #else
        status.st_mtim.tv_sec
        #endif
    }
}

/// A file read in chunks into one buffer kept for the whole drop, so a drop of any size holds one
/// chunk of its bytes. It is opened without following a link or waiting on what is not a file (a
/// link or a FIFO put where the walk found a file), and only as the walk found it: a regular file
/// of the walked size and time, and never one the walk found a placeholder iCloud has yet to
/// download, as opening one downloads it while the runner holds the drop.
struct DropReader: ~Copyable {
    /// Why a file could not be read as the walk found it.
    enum Refusal: Error {
        case unreadable
        case notDownloaded
        case changed
    }

    /// `SF_DATALESS` (xnu `sys/stat.h`): a file whose bytes are not on this device yet.
    private static let dataless: UInt32 = 0x4000_0000

    private let descriptor: Int32
    private let opened: Stamp

    /// What says a file changed: its size and its time of last change.
    private struct Stamp: Equatable {
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
    }

    /// `item` opened as the walk found it: refused as not downloaded, unopened, when the walk found
    /// it a placeholder.
    static func opened(_ item: DropWalk.Item) throws(Refusal) -> DropReader {
        guard !item.placeholder else { throw .notDownloaded }
        return try DropReader(item.local, as: item.entry)
    }

    init(_ path: String, as entry: DropEntry) throws(Refusal) {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw .unreadable }
        var status = stat()
        guard fstat(descriptor, &status) == 0, fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) & ~O_NONBLOCK) == 0 else {
            close(descriptor)
            throw .unreadable
        }
        if let refusal = Self.refusal(status, for: entry) {
            close(descriptor)
            throw refusal
        }
        self.descriptor = descriptor
        opened = Self.stamp(status)
    }

    /// Why a file of `status`, open, cannot be read as `entry` the walk found: not a regular file,
    /// or another size or time; nil when it can.
    static func refusal(_ status: stat, for entry: DropEntry) -> Refusal? {
        guard status.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        let stamp = stamp(status)
        guard stamp.size == entry.size, Int64(stamp.seconds) == entry.mtimeSeconds else { return .changed }
        return nil
    }

    deinit {
        close(descriptor)
    }

    /// Whether the file is as it was opened, by its size and time, once it was read.
    func unchanged() -> Bool {
        var status = stat()
        return fstat(descriptor, &status) == 0 && Self.stamp(status) == opened
    }

    private static func stamp(_ status: stat) -> Stamp {
        #if canImport(Darwin)
        Stamp(size: Int64(status.st_size), seconds: status.st_mtimespec.tv_sec, nanoseconds: status.st_mtimespec.tv_nsec)
        #else
        Stamp(size: Int64(status.st_size), seconds: status.st_mtim.tv_sec, nanoseconds: status.st_mtim.tv_nsec)
        #endif
    }

    /// Whether `status`, a walk's `lstat`, says a placeholder iCloud has yet to download.
    static func isPlaceholder(_ status: stat) -> Bool {
        #if canImport(Darwin)
        status.st_flags & dataless != 0
        #else
        false
        #endif
    }

    /// Up to `count` bytes into `buffer` from where the last read ended: how many, 0 at the end,
    /// nil when the read failed.
    func read(into buffer: inout [UInt8], count: Int) -> Int? {
        var got = 0
        while got < count {
            let read = buffer.withUnsafeMutableBytes { systemRead(descriptor, $0.baseAddress! + got, count - got) }
            guard read >= 0 else {
                if errno == EINTR { continue }
                return nil
            }
            guard read > 0 else { break }
            got += read
        }
        return got
    }
}

#if canImport(Darwin)
private let systemRead = Darwin.read
#else
private let systemRead = Glibc.read
#endif
