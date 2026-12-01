#if LOCAL_HOST
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation

/// This Mac's disk as its local workspaces and their files read it, and never write it: paths as
/// bytes, links resolved by the system or, inside a workspace's folder, step by step through the
/// folders held open (``Place``), and every failure its `errno`.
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
