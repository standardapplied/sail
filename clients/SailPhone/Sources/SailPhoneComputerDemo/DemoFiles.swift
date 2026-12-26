import Foundation
import SailAPI
import SailFiles
import SailPanels
import SailTerminalWire
import Synchronization

/// The demo's thread files (WIRE.md 4k), which no golden records: a small repository of a deal's pricing and its app, twelve files of
/// it changed, each file's words made here and plainly a demo's; answered over no network, as a host answers a files connection. A
/// launch may hold it never answering (`-files slow`), or losing its connection once it opened (`-files lost`).
@MainActor
public final class DemoFilesDoor: ThreadFilesDoor {
    public enum Mode: String, Sendable {
        case ok, slow, lost
    }

    private let mode: Mode

    public init(mode: Mode = .ok) {
        self.mode = mode
    }

    public func open(thread _: String) async throws(SailError) -> (place: ThreadPlace, source: any FilesSource) {
        (ThreadPlace(project: "deals", workspace: "t-00000725"), DemoFiles(mode: mode))
    }

    /// The demo's files whose paths hold every word, changed ones first, then by path, at most `limit`.
    public func documents(thread _: String, matching words: String, limit: Int) async throws(SailError) -> ThreadDocuments {
        let asked = words.lowercased().split(separator: " ").map(String.init)
        let changed = Set(DemoFiles.changed.map(\.0))
        let matching = DemoFiles.paths.filter { (path: String) -> Bool in asked.allSatisfy { path.lowercased().contains($0) } }
        let ranked = matching.sorted { (one: String, other: String) -> Bool in
            changed.contains(one) != changed.contains(other) ? changed.contains(one) : one < other
        }
        let at = Date(timeIntervalSince1970: 1_798_000_000)
        let documents = ranked.prefix(limit).map { (path: String) -> ThreadDocument in
            ThreadDocument(path: path, name: (path as NSString).lastPathComponent, kind: .known(.other), sizeBytes: 2_048, modifiedAt: at, changed: changed.contains(path))
        }
        return ThreadDocuments(documents: Array(documents), truncated: ranked.count > limit)
    }

    public func told(_: ChannelThread.Computer?, thread _: String) -> Bool {
        false
    }

    public func closed(thread _: String) {}
}

/// A files connection the demo answers itself: listings of its folders, its changes, and each file's bytes.
final class DemoFiles: FilesSource, @unchecked Sendable {
    private static let root = FileTree.workspaceHome + "/workspace"
    private let mode: DemoFilesDoor.Mode
    let events: AsyncStream<FilesSession.Event>
    private let sink: AsyncStream<FilesSession.Event>.Continuation

    init(mode: DemoFilesDoor.Mode) {
        self.mode = mode
        (events, sink) = AsyncStream.makeStream(of: FilesSession.Event.self)
    }

    func start() {
        sink.yield(.phase(.connecting))
        guard mode != .slow else { return }
        sink.yield(.phase(.connected))
        sink.yield(.admitted)
        if mode == .lost { sink.yield(.phase(.unreachable("The runner did not answer in time."))) }
    }

    func send(_ frames: [Frame]) {
        for frame in frames { answer(frame) }
    }

    func reconnectNow() {
        start()
    }

    func close() {
        sink.finish()
    }

    private func answer(_ frame: Frame) {
        switch frame {
        case let .filesList(id, path):
            let names = Self.tree[path.shown] ?? []
            let entries = names.map { name in
                let folder = name.hasSuffix("/")
                let named = folder ? String(name.dropLast()) : name
                let size = Int64(Self.words(path.shown + "/" + named)?.utf8.count ?? 2_048)
                return FileEntry(name: FileName(named), kind: .known(folder ? .folder : .file), target: .known(.none), size: size, mtimeNanos: 0, mode: 0o644)
            }
            let listing = FileListing(id: id, version: "demo", entries: FileTree.sorted(entries, onThisMac: false), more: false, truncated: false)
            sink.yield(.frame(.filesListing(listing)))
        case let .filesChanges(id):
            let entries = Self.changed.map { path, state in
                FileChange(path: FileName(Self.root + "/" + path), state: .known(state), from: FileName(""))
            }
            let list = FileChangeList(id: id, tookMillis: 40, root: FileName(Self.root), branch: "main", entries: entries, ignored: [], truncated: false, more: false)
            sink.yield(.frame(.filesChangeList(list)))
        case let .filesRead(id, path, _, _):
            let bytes = Self.bytes(path.shown)
            sink.yield(.frame(.filesData(id: id, version: "demo", bytes: bytes, eof: true, whole: true, digest: "demo")))
        default:
            break
        }
    }

    /// Each folder's entries, a folder's name ending in a slash.
    private static let tree: [String: [String]] = [
        root: ["app/", "docs/", "scripts/", "tests/", "README.md", "package.json", "export.bin"],
        root + "/app": ["src/", "package.json"],
        root + "/app/src": ["billing/", "index.ts"],
        root + "/app/src/billing": ["discounts.ts", "quote.ts", "tax.ts"],
        root + "/docs": ["northwind/", "handbook.md"],
        root + "/docs/northwind": ["pricing.md", "renewal-note.md", "terms.md"],
        root + "/scripts": ["deploy.sh"],
        root + "/tests": ["quote.test.ts"],
    ]

    /// Every file of the demo's tree, by its path under the computer's folder.
    static var paths: [String] {
        tree.flatMap { (folder: String, names: [String]) -> [String] in
            let under = folder == root ? "" : String(folder.dropFirst(root.count + 1)) + "/"
            return names.filter { !$0.hasSuffix("/") }.map { under + $0 }
        }
    }

    /// What differs from `HEAD`, as a host lists it.
    static let changed: [(String, ChangeState)] = [
        ("docs/northwind/pricing.md", .modified), ("docs/northwind/renewal-note.md", .added), ("app/src/billing/quote.ts", .modified),
        ("app/src/billing/tax.ts", .modified), ("app/src/billing/discounts.ts", .added), ("docs/northwind/terms.md", .renamed),
        ("README.md", .modified), ("package.json", .modified), ("scripts/deploy.sh", .modified), ("docs/handbook.md", .deleted),
        ("tests/quote.test.ts", .added), ("notes/todo.md", .untracked),
    ]

    private static func bytes(_ path: String) -> [UInt8] {
        if path.hasSuffix(".bin") { return (0 ..< 4_096).map { UInt8($0 % 251) } }
        return Array((words(path) ?? "// A demo file of Northwind's renewal.\n").utf8)
    }

    private static func words(_ path: String) -> String? {
        switch (path as NSString).lastPathComponent {
        case "pricing.md":
            "# Northwind pricing\n\nRenewal for 2027, three years.\n\n| Plan | Seats | Per seat | Year |\n|---|---|---|---|\n| Team | 120 | $38 | $54,720 |\n| Enterprise | 40 | $64 | $30,720 |\n\nDiscount: 12% for a three-year term, applied after tax.\n"
        case "renewal-note.md":
            "Hi Dana,\n\nThanks for a great year. Attached is the renewal for 2027: the same seats, a three-year term, and 12% off.\n\nThe new pricing holds until 31 January.\n"
        case "quote.ts":
            "import { tax } from './tax'\nimport { discount } from './discounts'\n\nexport function quote(seats: number, perSeat: number, years: number): number {\n  const base = seats * perSeat * 12\n  return Math.round(tax(base) * discount(years))\n}\n"
        case "README.md": "# Deals\n\nPricing, quotes and the notes that go with them.\n"
        default: nil
        }
    }
}
