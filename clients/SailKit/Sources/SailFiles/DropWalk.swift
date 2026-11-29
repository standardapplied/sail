#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import SailTerminalWire

/// The items of a drop as this Mac holds them, walked depth-first, as the runner takes a tree: each
/// top-level item, and a folder's entries right after it, in byte order. A link is skipped and
/// counted, never followed; so is anything that is neither a file nor a folder; a `.DS_Store` is
/// never sent; every name is sent NFC. The walk is made again for each pass (the totals, the
/// stream, a resume) rather than held, so a drop holds one folder's names at a time however many
/// items it has.
struct DropWalk: Sendable {
    /// One entry: where it is read on this Mac, how the runner is told of it, and, for a top-level
    /// item, its answer where its name is taken.
    struct Item {
        let local: String
        let entry: DropEntry
        let clash: DropClash?
    }

    /// What a whole walk found: its entries and bytes, what it skipped, and its top-level items, each
    /// with its answer where its name is taken.
    struct Totals: Equatable {
        var items: Int64 = 0
        var bytes: Int64 = 0
        var skipped = 0
        var tops: [DropItem] = []
    }

    /// A folder this Mac could not list, so the drop cannot be whole.
    struct Unreadable: Error {
        let path: FileName
    }

    let sources: [FileDrop.Source]

    /// Every entry in order, `visit` asked of each until it answers false: how many were skipped.
    @discardableResult
    func walk(_ visit: (Item) throws -> Bool) throws -> Int {
        var skipped = 0
        for source in sources {
            let name = Self.sent((source.path as NSString).lastPathComponent)
            guard try walk(source.path, as: name, clash: source.clash, skipped: &skipped, visit) else { break }
        }
        return skipped
    }

    /// The whole walk's totals.
    func totals() throws -> Totals {
        var totals = Totals()
        totals.skipped = try walk { item in
            totals.items += 1
            totals.bytes += item.entry.size
            if let clash = item.clash { totals.tops.append(DropItem(name: item.entry.path, clash: .known(clash))) }
            return true
        }
        return totals
    }

    private func walk(_ local: String, as path: String, clash: DropClash?, skipped: inout Int, _ visit: (Item) throws -> Bool) throws -> Bool {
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
        guard try visit(Item(local: local, entry: entry, clash: clash)) else { return false }
        guard folder else { return true }
        guard let listed = try? FileManager.default.contentsOfDirectory(atPath: local) else { throw Unreadable(path: entry.path) }
        for name in listed.filter({ $0 != ".DS_Store" }).sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            guard try walk(local + "/" + name, as: path + "/" + Self.sent(name), clash: nil, skipped: &skipped, visit) else { return false }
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
/// chunk of its bytes.
struct DropReader: ~Copyable {
    private let descriptor: Int32

    init?(_ path: String) {
        descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { return nil }
    }

    deinit {
        close(descriptor)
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
