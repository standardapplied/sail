import Foundation
import SailAPI
import SailTerminalWire

/// What a workspace's files panel holds of its tree, and what it asks the host: the listings of the
/// folders it shows, by path; which folders are expanded (the root always); each folder's refusal; and
/// whether it is live. Names and kinds only, so a file's contents changing never moves a row.
///
/// Every change is a fresh listing: a folder the watch names is listed again whole and replaces the
/// one held, and the rows keep the person's selection, expansion and scroll by path. The watch set is
/// what is shown: every expanded folder, at the version its listing came at; collapsing a folder, or
/// its leaving its parent, drops it and what was expanded under it. A folder that changed while it was
/// listed is asked again at the next tick, so one that never stops changing is asked once a tick and
/// holds back nothing else. A tree is live once a tick or a listing comes after admission, and not
/// once it has heard none for ``silence``.
///
/// Nothing here speaks to a connection: each change answers the frames to send, and the caller sends
/// them, so the whole of it is tested on its own.
public struct FileTree: Sendable {
    /// How long the tree may hear no tick and still say it is live.
    public static let silence = 2.0
    /// How long an entry that appeared through the watch is marked new.
    public static let newFor = 10.0
    /// How many paths a watch holds: past it, the root and the folders expanded most recently.
    public static let watchCap = 1024
    /// How many listings of a folder refused as changed in a row make it unsettled, said as such.
    public static let unsettledAfter = 3
    /// What a folder holding more than the host lists says.
    public static func truncatedNote(_ shown: Int) -> String {
        "This folder has more than \(shown.formatted()) entries; Sail shows \(shown.formatted()) of them."
    }

    /// A folder as last listed: its entries in the order shown, and the version it was listed at.
    public struct Folder: Equatable, Sendable {
        public var entries: [FileEntry]
        public var version: String
        public var truncated: Bool
    }

    /// One row as the panel shows it.
    public struct Row: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// A folder, or a link to one, which expands.
            case folder
            case file
            /// A pipe, a socket or a device.
            case other
            /// A link that leads back to itself or nowhere.
            case brokenLink
            /// Words under a folder: its refusal, or that it holds more than is shown.
            case note
        }

        /// Its path, which is also its id, as bytes: a note's is its folder's with a suffix no file
        /// name can hold.
        public let path: FileName
        /// Its name as a person reads it.
        public let name: String
        public let depth: Int
        public let kind: Kind
        public let expanded: Bool
        /// A refusal's note: why its folder was refused.
        public let refusal: Refused?
    }

    /// Why a folder was refused: its kind, which decides what is offered, and its sentence.
    public struct Refused: Equatable, Sendable {
        public let kind: Open<FileRefusal>
        public let words: String
    }

    /// The folder this tree shows: the workspace's own at first, and any the person opens as the
    /// root since (``reroot(_:)``).
    public private(set) var root: FileName
    /// The workspace's own folder, kept whatever the root: where a terminal's path is looked for.
    public let folder: FileName
    /// The folder `~` names where the tree's files are: the workspace's home on the runner, or the
    /// person's on this Mac.
    public let home: String
    /// The folder is on this Mac, read from its disk, not a workspace's on the runner.
    public let onThisMac: Bool
    public private(set) var folders: [FileName: Folder] = [:]
    public private(set) var expanded: Set<FileName>
    /// The folders expanded, the oldest expansion first: which the watch follows past its cap.
    private var recency: [FileName] = []
    public private(set) var refusals: [FileName: Refused] = [:]
    /// When each entry that appeared in a folder already shown was first listed.
    private var appeared: [FileName: Double] = [:]
    /// Entries the person asked this app to make and the watch has not listed yet: they know of
    /// them, so they are never marked new.
    private var awaitedOwn: Set<FileName> = []
    /// Broken links opened: each says why under it.
    private var explained: Set<FileName> = []
    /// Moves whenever the rows may have changed, and only then: what a redraw is skipped by.
    public private(set) var revision = 0
    /// The folder the last whole listing was of.
    public private(set) var lastListed: FileName?
    /// Whether a connection is admitted now.
    public private(set) var connected = false
    /// When the last tick, or the last listing, was heard, in the caller's seconds.
    public private(set) var heard: Double?
    /// Whether a tick or a listing has come since this connection was admitted.
    private var heardSinceAdmission = false
    private var pending: [Int32: Pending] = [:]
    /// Folders listed again while a listing of them is under way: listed once more after it.
    private var again: Set<FileName> = []
    /// Folders that changed while they were listed: asked again at the next tick, and no sooner
    /// however often the host names them meanwhile.
    private var atTick: Set<FileName> = []
    /// How many listings of each folder were refused as changed since one was taken.
    private var refusedInARow: [FileName: Int] = [:]
    /// When each folder's listing shown was taken.
    private var listedAt: [FileName: Double] = [:]
    /// The listings an admission asked: the watch waits for the last of them, then goes once.
    private var batch: Set<Int32> = []
    /// The watch set this connection was last sent.
    private var sent: [WatchedPath]?
    /// The file open in the pane, watched beside the folders at the version its pane holds.
    private var file: WatchedPath?
    /// Each folder's latest listing asked: an older one answering after it is not taken.
    private var latest: [FileName: Int32] = [:]
    private var nextID: Int32 = 1

    private struct Pending {
        let path: FileName
        var entries: [FileEntry] = []
    }

    /// When the panel asked for the tree, in the caller's seconds: how long a first listing has
    /// been waited for is counted from here.
    public let opened: Double

    /// A workspace's tree on the runner, its folder under the workspace's home, rooted at `root`
    /// (the folder, unless one was opened as the root), asked for at `opened`.
    public init(root: FileName? = nil, openedAt opened: Double = 0) {
        self.init(folder: FileName(Self.workspaceHome + "/workspace"), root: root, home: Self.workspaceHome, onThisMac: false, openedAt: opened)
    }

    /// The home of every workspace on a runner.
    public static let workspaceHome = "/home/dev"

    /// The tree of `folder` on this Mac, rooted at `root` (the folder, unless one was opened as the
    /// root), `home` the person's home folder.
    public init(folder: FileName, root: FileName? = nil, home: String, openedAt opened: Double = 0) {
        self.init(folder: folder, root: root, home: home, onThisMac: true, openedAt: opened)
    }

    /// A `root` asked above ``top`` (a root kept, restored or typed) is never had: the folder instead.
    private init(folder: FileName, root: FileName?, home: String, onThisMac: Bool, openedAt opened: Double) {
        self.folder = folder
        let top = Self.top(folder: folder, home: home, onThisMac: onThisMac)
        self.root = root.flatMap { $0 == top || $0.isUnder(top) ? $0 : nil } ?? folder
        self.home = home
        self.onThisMac = onThisMac
        expanded = [self.root]
        self.opened = opened
    }

    /// The root as a person reads it: under the home from it ("~/workspace"), else whole, the home
    /// too, as this Mac's workspaces say a folder, here on every platform the kit builds for.
    public var rootName: String {
        let path = root.shown
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// The highest folder the tree may be rooted at: the workspace's home on the runner, whose host
    /// refuses any path above it; the workspace's own folder on this Mac, whose source reads nothing
    /// outside it.
    public var top: FileName {
        Self.top(folder: folder, home: home, onThisMac: onThisMac)
    }

    private static func top(folder: FileName, home: String, onThisMac: Bool) -> FileName {
        onThisMac ? folder : FileName(home)
    }

    /// The folder holding the root asked for, which Up One Level roots the tree at, so two quick
    /// clicks climb two levels; nil at ``top``.
    public var up: FileName? {
        let asked = rooting ?? root
        return asked.isUnder(top) ? asked.holder : nil
    }

    /// The folder asked to be the root, until its listing comes.
    public private(set) var rooting: FileName?
    /// Why the last folder asked to be the root was refused; the root stayed where it was.
    public private(set) var refusedRoot: String?

    /// Asks for `path` to be the root (Open as Root, Up One Level): its listing asked, the tree as
    /// it is until the listing comes, then the tree of `path` alone, the root expanded and the rest
    /// shut, watched from then on; refused, the tree stays and ``refusedRoot`` says why. Asked
    /// again at each admission until answered.
    public mutating func reroot(_ path: FileName) -> [Frame] {
        refusedRoot = nil
        guard path != root else {
            rooting = nil
            return []
        }
        guard path != rooting else { return [] }
        rooting = path
        return connected ? [list(path)] : []
    }

    /// Whether the tree is the workspace's truth: admitted, and a tick or a listing heard within
    /// ``silence`` of `now`.
    public func isLive(at now: Double) -> Bool {
        guard connected, heardSinceAdmission, let heard else { return false }
        return now - heard <= Self.silence
    }

    /// Whether entry `path` appeared through the watch within ``newFor`` of `now`: an entry of a
    /// folder's first listing never did.
    public func isNew(_ path: FileName, at now: Double) -> Bool {
        guard let since = appeared[path] else { return false }
        return now - since <= Self.newFor
    }

    /// The person asked this app to make `path` (a new file or folder, a rename, a move, a drop): it
    /// is not marked new when the watch lists it. `made` false, the workspace refused.
    public mutating func expectOwn(_ path: FileName, made: Bool = true) {
        if made { awaitedOwn.insert(path) } else { awaitedOwn.remove(path) }
    }

    /// The entries marked new at `now`.
    public func newPaths(at now: Double) -> Set<FileName> {
        Set(appeared.filter { now - $0.value <= Self.newFor }.keys)
    }

    /// When the last mark of an entry new at `now` ends.
    public func nextCueEnd(after now: Double) -> Double? {
        appeared.values.map { $0 + Self.newFor }.filter { $0 > now }.min()
    }

    /// Whether `refused` offers Open Settings: a folder on this Mac that its privacy keeps Sail out
    /// of, which Settings may change.
    public func offersSettings(_ refused: Refused) -> Bool {
        onThisMac && refused.kind == .known(.notPermitted)
    }

    /// Whether the root has been listed, or refused.
    public var rootKnown: Bool {
        folders[root] != nil || refusals[root] != nil
    }

    /// The first folder, by path, whose listings were refused as changed ``unsettledAfter`` times in
    /// a row, with when the listing shown of it was taken, if one was.
    public var unsettled: (path: FileName, shownAsOf: Double?)? {
        refusedInARow.filter { $0.value >= Self.unsettledAfter && expanded.contains($0.key) }.keys
            .min { $0.bytes.lexicographicallyPrecedes($1.bytes) }
            .map { ($0, listedAt[$0]) }
    }

    /// How a folder is named to a person: under the root by its path there, the root by its name.
    public func shownName(of path: FileName) -> String {
        path == root ? rootName : FileName(Array(path.bytes.dropFirst(root.slashed.count))).shown
    }

    /// Whether every expanded folder is followed live: false past ``watchCap``.
    public var followsAll: Bool {
        expanded.count <= Self.watchCap - (file == nil ? 0 : 1)
    }

    /// The watch set: the open file first, then the root and the folders expanded most recently, up
    /// to ``watchCap`` in all, each held at the version its listing or read came at.
    public var watchSet: [WatchedPath] {
        let followed = [root] + recency.suffix(Self.watchCap - 1 - (file == nil ? 0 : 1))
        let shown = followed.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }.compactMap { path in folders[path].map { WatchedPath(path: path, version: $0.version) } }
        return shown + [file].compactMap { $0 }
    }

    /// The file open in the pane, at the version its pane holds, or none: watched from now on.
    public mutating func watchFile(_ file: WatchedPath?) -> [Frame] {
        self.file = file
        return connected ? watch() : []
    }

    /// A connection was admitted: the watch set is sent again and every expanded folder listed again.
    public mutating func admitted() -> [Frame] {
        connected = true
        heardSinceAdmission = false
        pending = [:]
        again = []
        atTick = []
        refusedInARow = [:]
        sent = nil
        let watch = self.watch()
        let listings = (expanded.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) } + [rooting].compactMap { $0 }).map { list($0) }
        batch = Set(pending.keys)
        return watch + listings
    }

    /// The connection ended: what is held stays, and is not live.
    public mutating func disconnected() {
        connected = false
        pending = [:]
        again = []
        atTick = []
        batch = []
    }

    /// Expands folder `path`: listed when it is not held, and watched.
    public mutating func expand(_ path: FileName) -> [Frame] {
        guard !expanded.contains(path) else { return [] }
        expanded.insert(path)
        recency.append(path)
        revision += 1
        guard connected else { return [] }
        return [list(path)]
    }

    /// Opens the row at `path` as the person does: a folder expands; a broken link says why under it;
    /// a file, or a pipe, socket or device, opens nothing here.
    public mutating func open(_ path: FileName) -> [Frame] {
        guard let row = rows.first(where: { $0.path == path }) else { return [] }
        switch row.kind {
        case .folder: return expand(path)
        case .brokenLink:
            explained.insert(path)
            revision += 1
            return []
        default: return []
        }
    }

    /// Collapses folder `path`: it, and every folder expanded under it, is dropped and no longer watched.
    public mutating func collapse(_ path: FileName) -> [Frame] {
        guard path != root, expanded.contains(path) else { return [] }
        drop(path)
        return connected ? watch() : []
    }

    /// What frame `frame` from the host asks of the tree, heard at `now`: listings gathered and held,
    /// refusals said, changed folders listed again, ticks heard.
    public mutating func receive(_ frame: Frame, at now: Double) -> [Frame] {
        switch frame {
        case .filesTick:
            hear(at: now)
            let due = atTick
            atTick = []
            return relist(due)
        case let .filesChanged(paths):
            return relist(Set(paths).subtracting(atTick))
        case let .filesListing(listing):
            guard var held = pending[listing.id] else { return [] }
            held.entries += listing.entries
            guard !listing.more else {
                pending[listing.id] = held
                return []
            }
            pending[listing.id] = nil
            hear(at: now)
            guard latest[held.path] == listing.id else { return batchDone() }
            lastListed = held.path
            let folder = Folder(entries: Self.sorted(held.entries, onThisMac: onThisMac), version: listing.version, truncated: listing.truncated)
            if held.path == rooting { rooted(at: held.path) }
            return took(folder, for: held.path, at: now)
        case let .filesRefused(id, kind, message):
            guard let held = pending.removeValue(forKey: id) else { return [] }
            hear(at: now)
            guard latest[held.path] == id, expanded.contains(held.path) || held.path == rooting else { return batchDone() }
            if kind == .known(.changed) {
                atTick.insert(held.path)
                refusedInARow[held.path, default: 0] += 1
                return batchDone()
            }
            if held.path == rooting {
                rooting = nil
                refusedRoot = message
                revision += 1
                return batchDone()
            }
            refusals[held.path] = Refused(kind: kind, words: message)
            folders[held.path] = nil
            revision += 1
            for path in expanded where path.isUnder(held.path) {
                drop(path)
            }
            return relisted(held.path) + batchDone()
        default:
            return []
        }
    }

    /// The rows shown: the root's entries, each expanded folder's under it, its refusal or the note
    /// that it holds more than shown under it in place. The root's own refusal is the panel's line
    /// (``FilesLine``), not a row.
    public var rows: [Row] {
        var rows: [Row] = []
        func add(_ path: FileName, depth: Int) {
            if let refusal = refusals[path] {
                guard path != root else { return }
                rows.append(Row(path: path.noted("note"), name: refusal.words, depth: depth, kind: .note, expanded: false, refusal: refusal))
                return
            }
            guard let folder = folders[path] else { return }
            for entry in folder.entries {
                let child = path.appending(entry.name)
                let kind = Self.kind(of: entry, onThisMac: onThisMac)
                let open = kind == .folder && expanded.contains(child)
                rows.append(Row(path: child, name: entry.name.shown, depth: depth, kind: kind, expanded: open, refusal: nil))
                if open { add(child, depth: depth + 1) }
                if kind == .brokenLink, explained.contains(child) {
                    let why = entry.target == .known(.loop) ? "This link leads back to itself." : "This link leads nowhere."
                    rows.append(Row(path: child.noted("why"), name: why, depth: depth + 1, kind: .note, expanded: false, refusal: nil))
                }
            }
            if folder.truncated {
                rows.append(Row(path: path.noted("more"), name: Self.truncatedNote(folder.entries.count), depth: depth, kind: .note, expanded: false, refusal: nil))
            }
        }
        add(root, depth: 0)
        return rows
    }

    /// The entry at `path`, as its folder's listing shown holds it.
    public func entry(at path: FileName) -> FileEntry? {
        guard let parent = parent(of: path) else { return nil }
        return folders[parent]?.entries.first { parent.appending($0.name) == path }
    }

    /// The folder holding `path`, nil for the root.
    public func parent(of path: FileName) -> FileName? {
        path == root ? nil : path.holder
    }

    /// This tree become `path`'s, its listing about to be taken: the root expanded and nothing else;
    /// the connection, the open file and the next request's id kept, and nothing the old tree still
    /// awaits, so no answer to it is taken.
    private mutating func rooted(at path: FileName) {
        var tree = FileTree(folder: folder, root: path, home: home, onThisMac: onThisMac, openedAt: opened)
        tree.connected = connected
        tree.heard = heard
        tree.heardSinceAdmission = heardSinceAdmission
        tree.file = file
        tree.nextID = nextID
        tree.revision = revision + 1
        self = tree
    }

    private mutating func took(_ folder: Folder, for path: FileName, at now: Double) -> [Frame] {
        guard expanded.contains(path) else { return relisted(path) }
        appeared = appeared.filter { now - $0.value <= Self.newFor }
        if let shown = folders[path] {
            let had = Set(shown.entries.map(\.name))
            for entry in folder.entries where !had.contains(entry.name) && !awaitedOwn.contains(path.appending(entry.name)) {
                appeared[path.appending(entry.name)] = now
            }
        }
        awaitedOwn.subtract(folder.entries.map { path.appending($0.name) })
        folders[path] = folder
        refusals[path] = nil
        refusedInARow[path] = nil
        listedAt[path] = now
        revision += 1
        let shown = Set(folder.entries.filter { Self.kind(of: $0, onThisMac: onThisMac) == .folder }.map { path.appending($0.name) })
        for child in expanded where parent(of: child) == path && !shown.contains(child) {
            drop(child)
        }
        return relisted(path) + batchDone()
    }

    private mutating func hear(at now: Double) {
        heard = now
        heardSinceAdmission = true
    }

    /// Lists each expanded folder of `paths` again, or once more after the listing under way.
    private mutating func relist(_ paths: Set<FileName>) -> [Frame] {
        paths.filter { expanded.contains($0) || $0 == rooting }.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }.flatMap { path -> [Frame] in
            if pending.values.contains(where: { $0.path == path }) {
                again.insert(path)
                return []
            }
            return [list(path)]
        }
    }

    /// The watch set when it changed: after a listing taken, except while an admission's listings
    /// are still answering, after whose last it goes once; a reconnect of many folders sends it
    /// once, not with each, and no folder still being listed holds it back past its admission.
    private mutating func batchDone() -> [Frame] {
        batch = batch.filter { pending[$0] != nil }
        return batch.isEmpty ? watch() : []
    }

    /// The watch set, unless this connection already holds it as it is.
    private mutating func watch() -> [Frame] {
        let paths = watchSet
        guard paths != sent else { return [] }
        sent = paths
        return [.filesWatch(paths)]
    }

    /// A folder changed while it was being listed is listed once more.
    private mutating func relisted(_ path: FileName) -> [Frame] {
        guard again.remove(path) != nil, expanded.contains(path), connected else { return [] }
        return [list(path)]
    }

    private mutating func drop(_ path: FileName) {
        revision += 1
        recency.removeAll { $0 == path || $0.isUnder(path) }
        for child in expanded where child == path || child.isUnder(path) {
            expanded.remove(child)
            folders[child] = nil
            refusals[child] = nil
            again.remove(child)
            atTick.remove(child)
            refusedInARow[child] = nil
            listedAt[child] = nil
        }
    }

    private mutating func list(_ path: FileName) -> Frame {
        let id = nextID
        nextID += 1
        pending[id] = Pending(path: path)
        latest[path] = id
        return .filesList(id: id, path: path)
    }

    /// How an entry is shown: a folder or a link to one expands; a link that leads nowhere or back to
    /// itself is broken. On this Mac a link of unknown kind expands too: a listing never follows one
    /// out of the workspace or into a folder macOS asks about, so the person's opening it is what
    /// learns where it leads, and its listing, or the sentence saying why not, is shown under it.
    static func kind(of entry: FileEntry, onThisMac: Bool) -> Row.Kind {
        switch entry.kind {
        case .known(.folder): return .folder
        case .known(.file): return .file
        case .known(.link):
            switch entry.target {
            case .known(.folder): return .folder
            case .known(.file): return .file
            case .known(.missing), .known(.loop): return .brokenLink
            default: return onThisMac ? .folder : .other
            }
        default: return .other
        }
    }

    /// Folders first, as a tree on this Mac or not shows them, then as Finder sorts names. The
    /// connection's reader sorts each whole listing so before the main thread has it; sorted again
    /// here, a listing already in order costs one pass.
    public static func sorted(_ entries: [FileEntry], onThisMac: Bool) -> [FileEntry] {
        entries.sorted { one, other in
            let oneFolder = kind(of: one, onThisMac: onThisMac) == .folder, otherFolder = kind(of: other, onThisMac: onThisMac) == .folder
            if oneFolder != otherFolder { return oneFolder }
            let order = one.name.shown.localizedStandardCompare(other.name.shown)
            return order == .orderedSame ? one.name.bytes.lexicographicallyPrecedes(other.name.bytes) : order == .orderedAscending
        }
    }
}

extension FileName {
    /// The path of entry `name` in this folder.
    public func appending(_ name: FileName) -> FileName {
        FileName(slashed + name.bytes)
    }

    /// Whether this path lies somewhere under folder `folder`.
    public func isUnder(_ folder: FileName) -> Bool {
        let prefix = folder.slashed
        return bytes.count > prefix.count && bytes.starts(with: prefix)
    }

    /// The folder holding this path; nil for the disk's top, or a path with no folder.
    public var holder: FileName? {
        guard bytes.count > 1, let slash = bytes.lastIndex(of: 0x2F) else { return nil }
        return FileName(slash == 0 ? [0x2F] : Array(bytes[..<slash]))
    }

    /// What the path of every entry in this folder starts with: the folder and a slash, which the
    /// disk's top, the one path that ends in one, already is. Asked for every row drawn, so it
    /// makes one array and compares no other.
    public var slashed: [UInt8] {
        bytes.last == 0x2F ? bytes : bytes + [0x2F]
    }

    /// A row's path with a suffix no file name can hold (a NUL), for the words shown under it.
    func noted(_ what: String) -> FileName {
        FileName(bytes + [0] + Array(what.utf8))
    }

    /// The one string that names this path in a list and nowhere else: the path itself while it is
    /// UTF-8, else its bytes in hex after a NUL, which no UTF-8 path holds; so two names that read
    /// alike are never one row.
    public var key: String {
        String(validating: bytes, as: UTF8.self) ?? "\u{0}" + bytes.map { String(format: "%02x", $0) }.joined()
    }
}
