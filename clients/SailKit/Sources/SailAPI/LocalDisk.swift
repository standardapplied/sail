#if LOCAL_HOST
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation

/// This Mac's disk as its local workspaces and their files read and write it: paths as bytes, links
/// resolved by the system or, inside a workspace's folder, step by step through the folders held
/// open (``Place``), a write acting on a name in a folder held open (``Spot``), and every failure
/// its `errno`.
package enum LocalDisk {
    /// What a path is, as `stat` says it.
    package struct Node: Equatable, Sendable {
        package enum Kind: Equatable, Sendable {
            case folder, file, link
            /// A pipe, a socket or a device.
            case other
        }

        package let kind: Kind
        package let device: Int64
        package let inode: UInt64
        package let size: Int64
        package let modifiedNanos: Int64
        package let changedNanos: Int64
        package let mode: Int32

        /// Its version, opaque to a reader: it moves whenever the folder's names do, as the runner's
        /// host's does (device, inode, size, modification and change times).
        package var version: String {
            "\(device):\(inode):\(size):\(modifiedNanos):\(changedNanos)"
        }

        /// Whether `other` is this same file, however each was reached.
        package func isSame(as other: Node) -> Bool {
            device == other.device && inode == other.inode
        }

        init(_ status: stat) {
            let type = Int(status.st_mode) & Int(S_IFMT)
            kind = type == Int(S_IFDIR) ? .folder : type == Int(S_IFREG) ? .file : type == Int(S_IFLNK) ? .link : .other
            device = Int64(truncatingIfNeeded: status.st_dev)
            inode = UInt64(truncatingIfNeeded: status.st_ino)
            size = Int64(truncatingIfNeeded: status.st_size)
            #if canImport(Darwin)
            modifiedNanos = Self.nanos(status.st_mtimespec)
            changedNanos = Self.nanos(status.st_ctimespec)
            #else
            modifiedNanos = Self.nanos(status.st_mtim)
            changedNanos = Self.nanos(status.st_ctim)
            #endif
            mode = Int32(truncatingIfNeeded: Int(status.st_mode) & 0o7777)
        }

        private static func nanos(_ time: timespec) -> Int64 {
            Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec)
        }
    }

    /// A folder's entries as listed: each by its name and its own node (a link not followed), and
    /// where a link leads, nil for any other entry.
    package struct Entry: Equatable, Sendable {
        package let name: [UInt8]
        package let node: Node
        package let target: Leads?
    }

    /// Why the disk refused: its `errno`.
    package struct Failure: Error, Equatable, Sendable {
        package let code: Int32

        package var notFound: Bool {
            code == ENOENT || code == ENOTDIR
        }

        package var loops: Bool {
            code == ELOOP
        }

        /// Refused by a permission, the file's own (`EACCES`) or this Mac's privacy (`EPERM`).
        package var notPermitted: Bool {
            code == EACCES || code == EPERM
        }

        /// Refused by this Mac's privacy, which System Settings may change: a file's own permission
        /// is `EACCES`, where Settings cannot help.
        package var privacy: Bool {
            code == EPERM
        }
    }

    /// `path` with every link and `.` or `..` resolved, as `realpath` resolves it.
    package static func real(_ path: [UInt8]) -> Result<[UInt8], Failure> {
        guard !path.contains(0) else { return .failure(Failure(code: EINVAL)) }
        return terminated(path) { name in
            guard let resolved = realpath(name, nil) else { return .failure(Failure(code: errno)) }
            defer { free(resolved) }
            return .success(Array(UnsafeBufferPointer(start: resolved, count: strlen(resolved)).map { UInt8(bitPattern: $0) }))
        }
    }

    /// What `path` is: what it leads to when `following`, else the path itself.
    package static func node(_ path: [UInt8], following: Bool) -> Result<Node, Failure> {
        guard !path.contains(0) else { return .failure(Failure(code: EINVAL)) }
        return terminated(path) { name in
            var status = stat()
            return (following ? stat(name, &status) : lstat(name, &status)) == 0 ? .success(Node(status)) : .failure(Failure(code: errno))
        }
    }

    /// Where a link leads, as a walk from its folder finds it.
    package enum Leads: Equatable, Sendable {
        case to(Node)
        case refused(Failure)
        /// Out of the workspace's folder: never followed, and nothing there looked at.
        case outside
    }

    /// An open file as a read takes it: what it is now, and its bytes.
    package protocol Readable {
        var node: Node { get }
        /// At most `count` of its bytes from `offset`: fewer at its end.
        func bytes(at offset: Int64, count: Int) -> Result<[UInt8], Failure>
    }

    /// A file open for reading by its descriptor: what it is and what it holds are of that one file,
    /// however its path changes meanwhile.
    package struct Reading: Readable {
        fileprivate let descriptor: Int32

        package var node: Node {
            Node(status(of: descriptor))
        }

        package func bytes(at offset: Int64, count: Int) -> Result<[UInt8], Failure> {
            var buffer = [UInt8](repeating: 0, count: max(count, 1))
            let read = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, count, off_t(offset)) }
            guard read >= 0 else { return .failure(Failure(code: errno)) }
            return .success(Array(buffer.prefix(read)))
        }
    }

    /// A place inside a workspace's folder, reached through open folders: each step is looked up in
    /// the folder open before it (`fstatat`, `openat`, `readlinkat`, none following a link), never
    /// by a path from `/`, and a link on the way is read and walked where it leads. So a folder on
    /// the way swapped for a link after the walk passed it leads nowhere new: what is listed, read or
    /// looked at is reached from the folders held open, and a name that is now a link where a folder
    /// or a file was fails (`ELOOP`, `ENOTDIR`) rather than being followed. A `..` above the folder,
    /// or a link that leads out of it, ends the walk as outside before anything there is looked at.
    ///
    /// This holds from the folder as opened at the walk's start, by its real path; a folder swapped
    /// above it is the person's own disk, not the workspace's. A link that leads inside but is
    /// written through another spelling of the folder (an alias, another case or Unicode form) is
    /// taken as leading out: refused, the safe way to be wrong.
    ///
    /// It owns the folders it opened, and closes them when let go.
    package final class Place {
        /// The folders walked, the workspace's own first: the last holds ``name``.
        private var folders: [Int32]
        /// Those of ``folders`` this place opened, closed when it is let go.
        private var opened: [Int32]
        /// The workspace's folder by its real path, where an absolute link may lead.
        private let root: [UInt8]
        /// The place whose open folders this one walks on from, held while this one is.
        private let base: Place?
        /// Its name in the last folder: `.` for that folder itself.
        package private(set) var name: [UInt8] = [dot]
        /// What is here: the link itself at the end of a walk that does not follow it.
        package private(set) var node: Node
        /// The folder here, opened once for every walk on from it.
        private lazy var entered: Int32? = enter()

        private init(folders: [Int32], opened: [Int32], root: [UInt8], base: Place?, node: Node) {
            self.folders = folders
            self.opened = opened
            self.root = root
            self.base = base
            self.node = node
        }

        deinit {
            for descriptor in opened {
                close(descriptor)
            }
        }

        /// Folder `root`, by its real path, open to walk in.
        package static func folder(_ root: [UInt8]) -> Result<Place, Failure> {
            guard !root.contains(0) else { return .failure(Failure(code: EINVAL)) }
            let descriptor = terminated(root) { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            guard descriptor >= 0 else { return .failure(Failure(code: errno)) }
            return .success(Place(folders: [descriptor], opened: [descriptor], root: root, base: nil, node: Node(status(of: descriptor))))
        }

        /// Where `relative` leads on from here, a link at its end followed while `following`, or
        /// why not; nil when it leads out of the folder, or would look inside one of `closed`.
        package func walked(_ relative: [UInt8], following: Bool = true, closed: [Node] = []) -> Result<Place, Failure>? {
            guard !relative.contains(0) else { return .failure(Failure(code: EINVAL)) }
            let next = Place(folders: folders + [entered].compactMap { $0 }, opened: [], root: root, base: self, node: node)
            let steps = (name == [dot] || entered != nil ? [] : [name]) + LocalDisk.steps(relative)
            return next.walk(steps.reversed(), following: following, closed: closed).map { $0.map { next } }
        }

        /// Where link `name` here leads, walked from its folder and never inside one of `closed`.
        package func leads(_ name: [UInt8], closed: [Node] = []) -> Leads {
            switch walked(name, closed: closed) {
            case nil: .outside
            case let .failure(failure)?: .refused(failure)
            case let .success(place)?: .to(place.node)
            }
        }

        /// The folder here listed: its node as opened, at most `limit` of its entries, and whether
        /// it holds more. Each entry is said by its name, its own node and, for a link, where it
        /// leads as a walk from this folder finds it, a walk that would look inside one of the
        /// folders `closed` ending as outside, so a listing alone never looks there; one gone
        /// between the folder's read and its own is left out.
        package func entries(limit: Int, closed: [Node] = []) -> Result<(node: Node, entries: [Entry], truncated: Bool), Failure> {
            let descriptor = terminated(name) { openat(top, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            guard descriptor >= 0 else { return .failure(Failure(code: errno)) }
            guard let listed = fdopendir(descriptor) else {
                let code = errno
                close(descriptor)
                return .failure(Failure(code: code))
            }
            defer { closedir(listed) }
            let inside = Place(folders: (name == [dot] ? folders.dropLast() : folders) + [descriptor], opened: [], root: root, base: self, node: Node(status(of: descriptor)))
            var entries: [Entry] = []
            while let next = readdir(listed) {
                let name = withUnsafeBytes(of: &next.pointee.d_name) { Array($0.prefix { $0 != 0 }) }
                guard name != [dot], name != [dot, dot] else { continue }
                guard entries.count < limit else { return .success((inside.node, entries, true)) }
                guard case let .success(own) = at(descriptor, name) else { continue }
                entries.append(Entry(name: name, node: own, target: own.kind == .link ? inside.leads(name, closed: closed) : nil))
            }
            return .success((inside.node, entries, false))
        }

        /// The file here opened for reading, handed to `body` and closed after: never through a
        /// link, never waiting for a pipe's writer, and never taken as a terminal.
        package func reading<T>(_ body: (Reading) -> T) -> Result<T, Failure> {
            let descriptor = terminated(name) { openat(top, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_NOCTTY | O_CLOEXEC) }
            guard descriptor >= 0 else { return .failure(Failure(code: errno)) }
            defer { close(descriptor) }
            return .success(body(Reading(descriptor: descriptor)))
        }

        /// What is here, by its name in the folder that holds it, as a write takes it.
        package var spot: Spot {
            Spot(self, top, name)
        }

        /// Name `name` in the folder here, as a write takes it; nil for a place that is no folder,
        /// or a name no file can have.
        package func spot(_ name: [UInt8]) -> Spot? {
            guard node.kind == .folder, !name.isEmpty, name != here, name != up, !name.contains(0), !name.contains(slash) else { return nil }
            return (self.name == [dot] ? top : entered).map { Spot(self, $0, name) }
        }

        private var top: Int32 {
            folders[folders.count - 1]
        }

        /// `steps`, the next last, taken from here: nil the moment one leads out of the folder, or
        /// into one of `closed`.
        private func walk(_ steps: [[UInt8]], following: Bool, closed: [Node]) -> Result<Void, Failure>? {
            var steps = steps, links = 0
            while let step = steps.popLast() {
                if step == here { continue }
                if step == up {
                    guard folders.count > 1 else { return nil }
                    leave()
                    continue
                }
                let found: Node
                switch at(top, step) {
                case let .failure(failure): return .failure(failure)
                case let .success(node): found = node
                }
                if found.kind == .link, following || !steps.isEmpty {
                    guard links < maxLinks else { return .failure(Failure(code: ELOOP)) }
                    links += 1
                    let target: [UInt8]
                    switch link(top, step) {
                    case let .failure(failure): return .failure(failure)
                    case let .success(read): target = read
                    }
                    if target.first == slash {
                        guard target == root || target.starts(with: root + [slash]) else { return nil }
                        while folders.count > 1 {
                            leave()
                        }
                    }
                    steps += LocalDisk.steps(target.first == slash ? Array(target.dropFirst(root.count)) : target).reversed()
                    continue
                }
                guard !steps.isEmpty else {
                    (name, node) = (step, found)
                    return .success(())
                }
                guard found.kind == .folder else { return .failure(Failure(code: ENOTDIR)) }
                guard !closed.contains(where: { found.isSame(as: $0) }) else { return nil }
                let descriptor = terminated(step) { openat(top, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
                guard descriptor >= 0 else { return .failure(Failure(code: errno)) }
                folders.append(descriptor)
                opened.append(descriptor)
            }
            (name, node) = ([dot], Node(status(of: top)))
            return .success(())
        }

        /// The folder here opened, as a walk's step into it opens it: nil for a place that is no
        /// folder, or the folder that holds it, or one that is no longer a folder, which a walk on
        /// from here then finds as it is now.
        private func enter() -> Int32? {
            guard name != [dot], node.kind == .folder else { return nil }
            let descriptor = terminated(name) { openat(top, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            guard descriptor >= 0 else { return nil }
            opened.append(descriptor)
            return descriptor
        }

        /// Back to the folder holding the last one, closing it if this place opened it.
        private func leave() {
            let descriptor = folders.removeLast()
            if let held = opened.lastIndex(of: descriptor) {
                opened.remove(at: held)
                close(descriptor)
            }
        }
    }

    /// A name in a folder held open, as a write takes it: never followed, whatever it is, so a link
    /// is made, moved or removed as itself, and the folder is the one walked to however its path
    /// changes meanwhile.
    package struct Spot {
        /// The place that holds the folder open while this spot is.
        private let place: Place
        private let folder: Int32
        package let name: [UInt8]

        fileprivate init(_ place: Place, _ folder: Int32, _ name: [UInt8]) {
            self.place = place
            self.folder = folder
            self.name = name
        }

        /// What is here now, a link as itself.
        package var node: Result<Node, Failure> {
            at(folder, name)
        }

        /// Whether Sail may write what is here, by its own permissions.
        package var writable: Bool {
            terminated(name) { faccessat(folder, $0, W_OK, AT_EACCESS) == 0 }
        }

        /// Whether the folder was read and does not list this name as it is spelled: a disk that
        /// takes it for another (in another case or form) holds the two as one.
        package var isUnlisted: Bool {
            names(folder).map { !$0.contains(name) } ?? false
        }

        /// Whether `other` is a name in this same folder.
        package func isBeside(_ other: Spot) -> Bool {
            Node(status(of: folder)).isSame(as: Node(status(of: other.folder)))
        }

        /// A folder, or an empty file, made here in one call that never takes a name already there
        /// (`EEXIST`).
        package func make(folder isFolder: Bool) -> Result<Void, Failure> {
            let made = terminated(name) { name in
                isFolder ? mkdirat(folder, name, 0o777) : openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
            }
            guard made >= 0 else { return .failure(Failure(code: errno)) }
            if !isFolder { close(made) }
            return .success(())
        }

        /// What is here moved to `other`, in one call that never replaces a name there (`EEXIST`):
        /// a folder never into itself (`EINVAL`), never to another disk (`EXDEV`).
        package func move(to other: Spot) -> Result<Void, Failure> {
            terminated(name) { from in
                terminated(other.name) { to in renamedExclusively(folder, from, other.folder, to) == 0 ? .success(()) : .failure(Failure(code: errno)) }
            }
        }

        /// What is here moved to `other` in one call, replacing what is there: a save's temporary
        /// over its file, or a name over this same file's in another case or form.
        package func move(over other: Spot) -> Result<Void, Failure> {
            terminated(name) { from in
                terminated(other.name) { to in renameat(folder, from, other.folder, to) == 0 ? .success(()) : .failure(Failure(code: errno)) }
            }
        }

        /// What is here removed for good, a link as itself, a folder with all it holds on this
        /// folder's own disk, nothing followed; whatever could not be removed stays.
        package func remove() {
            guard case let .success(node) = node else { return }
            removing(folder, name, node, device: Node(status(of: folder)).device)
        }

        /// A new temporary file beside this one, holding `bytes` and synced to the disk; nothing is
        /// left of it when it cannot be made whole. One `replacing` a file is its owner's alone
        /// from its first byte, as the runner's (`mktemp`), until it takes that file's mode
        /// (``keeping(_:)``); a new name's has the mode the person's umask gives a new file, its
        /// last.
        package func temporary(holding bytes: [UInt8], replacing: Bool) -> Result<Spot, Failure> {
            let made = Spot(place, folder, temporaryName())
            let descriptor = terminated(made.name) { openat(folder, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, replacing ? 0o600 : 0o666) }
            guard descriptor >= 0 else { return .failure(Failure(code: errno)) }
            defer { close(descriptor) }
            var written = 0
            while written < bytes.count {
                let wrote = bytes[written...].withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
                guard wrote > 0 || (wrote < 0 && errno == EINTR) else { return made.unmade(Failure(code: wrote < 0 ? errno : EIO)) }
                written += max(wrote, 0)
            }
            guard fsync(descriptor) == 0 else { return made.unmade(Failure(code: errno)) }
            return .success(made)
        }

        /// This temporary given what `original`, the file it is to replace, carries beyond its
        /// bytes: its group where Sail may set it, its mode (``carried(_:inItsGroup:)``), and on a
        /// Mac its extended attributes (Finder's tags and comments among them), its creation date,
        /// whether Finder hides it and, last, its access control list, as a Mac's own save keeps
        /// them. Its modification date stays its own, and a file's owner stays the person saving,
        /// as on a runner. An attribute, a date or a flag this Mac will not let be copied is left,
        /// as its own `copyfile` leaves it; the mode or the access list not taken is the failure,
        /// so new bytes are never more open than the file was.
        package func keeping(_ original: Spot) -> Result<Void, Failure> {
            let from = terminated(original.name) { openat(original.folder, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_NOCTTY | O_CLOEXEC) }
            guard from >= 0 else { return .failure(Failure(code: errno)) }
            defer { close(from) }
            let to = terminated(name) { openat(folder, $0, O_WRONLY | O_NOFOLLOW | O_CLOEXEC) }
            guard to >= 0 else { return .failure(Failure(code: errno)) }
            defer { close(to) }
            let carried = status(of: from)
            #if canImport(Darwin)
            _ = fcopyfile(from, to, nil, copyfile_flags_t(COPYFILE_XATTR))
            var created = carried.st_birthtimespec
            var asked = attrlist(bitmapcount: u_short(ATTR_BIT_MAP_COUNT), reserved: 0, commonattr: attrgroup_t(ATTR_CMN_CRTIME), volattr: 0, dirattr: 0, fileattr: 0, forkattr: 0)
            _ = fsetattrlist(to, &asked, &created, MemoryLayout<timespec>.size, 0)
            _ = fchflags(to, carried.st_flags & UInt32(UF_HIDDEN))
            #endif
            let inItsGroup = fchown(to, uid_t.max, carried.st_gid) == 0
            guard fchmod(to, LocalDisk.carried(carried.st_mode, inItsGroup: inItsGroup)) == 0 else { return .failure(Failure(code: errno)) }
            #if canImport(Darwin)
            guard fcopyfile(from, to, nil, copyfile_flags_t(COPYFILE_ACL)) == 0 else { return .failure(Failure(code: errno)) }
            #endif
            return .success(())
        }

        /// This file, a temporary, removed by its name alone, never as a folder: on a Mac its
        /// access control list is cleared first, since one taken from a file that denies its
        /// delete denies the temporary's too.
        package func discard() {
            #if canImport(Darwin)
            let descriptor = terminated(name) { openat(folder, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_NOCTTY | O_CLOEXEC) }
            if descriptor >= 0 {
                if Node(status(of: descriptor)).kind == .file, let empty = acl_init(0) {
                    _ = acl_set_fd_np(descriptor, empty, ACL_TYPE_EXTENDED)
                    acl_free(UnsafeMutableRawPointer(empty))
                }
                close(descriptor)
            }
            #endif
            _ = terminated(name) { unlinkat(folder, $0, 0) }
        }

        /// This file, a temporary, removed: `failure` said.
        fileprivate func unmade<T>(_ failure: Failure) -> Result<T, Failure> {
            discard()
            return .failure(failure)
        }

        /// The temporaries in this folder older than `age` seconds removed: Sail's own, left by a
        /// save that ended before its rename (the app ended mid-way), each a file, never a link.
        package func sweep(olderThan age: Int64) {
            let now = Int64(time(nil))
            for name in names(folder) ?? [] where isTemporary(name) {
                var found = stat()
                guard terminated(name, { fstatat(folder, $0, &found, AT_SYMLINK_NOFOLLOW) }) == 0, Node(found).kind == .file, now - Node(found).modifiedNanos / 1_000_000_000 > age else {
                    continue
                }
                _ = terminated(name) { unlinkat(folder, $0, 0) }
            }
        }

        /// The folder's names made durable, as Sail's own writes elsewhere make them.
        package func synced() {
            fsync(folder)
        }

        /// The bytes free on this folder's disk.
        package var free: Int64 {
            var disk = statvfs()
            guard fstatvfs(folder, &disk) == 0 else { return 0 }
            return Int64(disk.f_bavail) * Int64(disk.f_frsize)
        }
    }

    /// The name a save's temporary starts with, as the runner's (`FileScripts.SAVING`).
    package static let saving = Array(".sail-save-".utf8)
    private static let temporaryEnd = Array(".part".utf8)
    private static let temporaryLetters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".utf8)

    /// Whether `name` is the exact shape of a save's temporary (`FileScripts.TEMPORARY_SHAPE`):
    /// the prefix, ten letters or digits, `.part`. Only that shape is hidden and swept, and never
    /// made as a name; a person's `.sail-save-notes` is theirs.
    package static func isTemporary(_ name: [UInt8]) -> Bool {
        name.count == saving.count + 10 + temporaryEnd.count && name.starts(with: saving) && name.suffix(temporaryEnd.count).elementsEqual(temporaryEnd)
            && name.dropFirst(saving.count).prefix(10).allSatisfy(temporaryLetters.contains)
    }

    private static func temporaryName() -> [UInt8] {
        saving + (0 ..< 10).map { _ in temporaryLetters[Int.random(in: temporaryLetters.indices)] } + temporaryEnd
    }

    /// The levels below the folder it deletes a delete descends: each holds one folder open and
    /// takes its share of the writer's stack, so a tree deeper than this is left from there down,
    /// and said so, never crashing the app.
    static let deepest = 128

    /// The mode new bytes take from the file they replace: its own, less the set-id bits, as any
    /// write to a file drops them, and less its group's bits when the file's group could not be
    /// kept, so the group the new file has instead never gains them.
    static func carried(_ mode: mode_t, inItsGroup: Bool) -> mode_t {
        mode & (inItsGroup ? 0o1777 : 0o1707)
    }

    /// `name` in open folder `folder`, which is `node`, removed, nothing followed: a folder's
    /// entries first, never on another disk than `device`; one gone meanwhile is removed. Each
    /// level down holds one folder open, so a tree deeper than this app may hold open, or than
    /// ``deepest`` levels below `depth`, is left in part, and said so.
    static func removing(_ folder: Int32, _ name: [UInt8], _ node: Node, device: Int64, depth: Int = 0) {
        guard node.kind == .folder else {
            _ = terminated(name) { unlinkat(folder, $0, 0) }
            return
        }
        guard node.device == device, depth < deepest else { return }
        let descriptor = terminated(name) { openat(folder, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard descriptor >= 0 else { return }
        for entry in names(descriptor) ?? [] {
            if case let .success(child) = at(descriptor, entry) { removing(descriptor, entry, child, device: device, depth: depth + 1) }
        }
        close(descriptor)
        _ = terminated(name) { unlinkat(folder, $0, AT_REMOVEDIR) }
    }

    /// The names open folder `folder` holds, `.` and `..` left out; nil when it cannot be read.
    private static func names(_ folder: Int32) -> [[UInt8]]? {
        let descriptor = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        guard let listed = fdopendir(descriptor) else {
            close(descriptor)
            return nil
        }
        defer { closedir(listed) }
        var names: [[UInt8]] = []
        while let next = readdir(listed) {
            let name = withUnsafeBytes(of: &next.pointee.d_name) { Array($0.prefix { $0 != 0 }) }
            if name != here, name != up { names.append(name) }
        }
        return names
    }

    #if canImport(Darwin)
    private static func renamedExclusively(_ from: Int32, _ fromName: UnsafePointer<CChar>, _ to: Int32, _ toName: UnsafePointer<CChar>) -> Int32 {
        renameatx_np(from, fromName, to, toName, UInt32(RENAME_EXCL))
    }
    #else
    private typealias Renaming = @convention(c) (Int32, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, UInt32) -> Int32
    /// glibc's `renameat2`, which its Swift module does not declare.
    private static let renameat2 = dlsym(nil, "renameat2").map { unsafeBitCast($0, to: Renaming.self) }
    /// `RENAME_NOREPLACE`, from `linux/fs.h`.
    private static let noReplace: UInt32 = 1

    private static func renamedExclusively(_ from: Int32, _ fromName: UnsafePointer<CChar>, _ to: Int32, _ toName: UnsafePointer<CChar>) -> Int32 {
        guard let renameat2 else {
            errno = ENOSYS
            return -1
        }
        return renameat2(from, fromName, to, toName, noReplace)
    }
    #endif

    private static let slash: UInt8 = 0x2F
    private static let dot: UInt8 = 0x2E
    private static let here = [dot]
    private static let up = [dot, dot]
    /// The most links one path is resolved through, as the system's own bound.
    private static let maxLinks = 40

    private static func steps(_ path: [UInt8]) -> [[UInt8]] {
        path.split(separator: slash).map(Array.init)
    }

    /// Where link `name` in open folder `folder` leads, as it is written: `EINVAL`, a name no
    /// longer a link since it was looked at, is the name changed, as gone.
    private static func link(_ folder: Int32, _ name: [UInt8]) -> Result<[UInt8], Failure> {
        terminated(name) { name in
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let count = readlinkat(folder, name, &buffer, buffer.count)
            guard count >= 0 else { return .failure(Failure(code: errno == EINVAL ? ENOENT : errno)) }
            return .success(buffer.prefix(count).map { UInt8(bitPattern: $0) })
        }
    }

    /// What `name` in open folder `folder` is itself, a link not followed.
    private static func at(_ folder: Int32, _ name: [UInt8]) -> Result<Node, Failure> {
        terminated(name) { name in
            var status = stat()
            return fstatat(folder, name, &status, AT_SYMLINK_NOFOLLOW) == 0 ? .success(Node(status)) : .failure(Failure(code: errno))
        }
    }

    private static func status(of descriptor: Int32) -> stat {
        var status = stat()
        fstat(descriptor, &status)
        return status
    }

    private static func terminated<T>(_ bytes: [UInt8], _ body: (UnsafePointer<CChar>) -> T) -> T {
        (bytes + [0]).withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { body($0.baseAddress!) }
        }
    }
}
#endif
