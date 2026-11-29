#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation

/// This Mac's disk as its local workspaces and their files read it, and never write it: paths as
/// bytes, links resolved by the system or step by step inside a folder, and every failure its
/// `errno`.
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
        package let target: Result<Node, Failure>?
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

    /// Where `relative`, a path inside folder `root` (resolved already, as ``real(_:)`` answers it),
    /// leads: each step taken from `root` as `realpath` takes it, `.`, `..` and every link on the
    /// way, and nil the moment a step would leave `root`, before anything past it is looked at.
    package static func real(_ relative: [UInt8], within root: [UInt8]) -> Result<[UInt8], Failure>? {
        guard !relative.contains(0) else { return .failure(Failure(code: EINVAL)) }
        var at = root, steps = Self.steps(relative), links = 0
        while !steps.isEmpty {
            let step = steps.removeFirst()
            if step == [dot] { continue }
            if step == [dot, dot] {
                guard at != root else { return nil }
                at = Array(at[..<at.lastIndex(of: slash)!])
                continue
            }
            let next = at + [slash] + step
            switch node(next, following: false) {
            case let .failure(failure):
                return .failure(failure)
            case let .success(found) where found.kind == .link:
                guard links < maxLinks else { return .failure(Failure(code: ELOOP)) }
                links += 1
                let target: [UInt8]
                switch link(next) {
                case let .failure(failure): return .failure(failure)
                case let .success(read): target = read
                }
                guard target.first == slash else {
                    steps = Self.steps(target) + steps
                    continue
                }
                guard target == root || target.starts(with: root + [slash]) else { return nil }
                at = root
                steps = Self.steps(Array(target.dropFirst(root.count))) + steps
            case .success:
                at = next
            }
        }
        return .success(at)
    }

    /// Whether `path`, resolved, is where a disk is mounted, `/` among them: a whole volume, never
    /// one folder on it.
    package static func isVolumeRoot(_ path: [UInt8]) -> Bool {
        guard path != [slash] else { return true }
        #if canImport(Darwin)
        return terminated(path) { name in
            var volume = statfs()
            guard statfs(name, &volume) == 0 else { return false }
            return withUnsafeBytes(of: &volume.f_mntonname) { Array($0.prefix { $0 != 0 }) } == path
        }
        #else
        guard case let .success(own) = node(path, following: true), case let .success(above) = node(path + [slash, dot, dot], following: true) else { return false }
        return own.device != above.device
        #endif
    }

    /// A file open for reading by its descriptor: what it is and what it holds are of that one file,
    /// however its path changes meanwhile.
    package struct Reading {
        fileprivate let descriptor: Int32

        /// What the file is now.
        package var node: Node {
            var status = stat()
            fstat(descriptor, &status)
            return Node(status)
        }

        /// At most `count` of its bytes from `offset`: fewer at its end.
        package func bytes(at offset: Int64, count: Int) -> Result<[UInt8], Failure> {
            var buffer = [UInt8](repeating: 0, count: max(count, 1))
            let read = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, count, off_t(offset)) }
            guard read >= 0 else { return .failure(Failure(code: errno)) }
            return .success(Array(buffer.prefix(read)))
        }
    }

    /// `path` opened for reading, handed to `body` and closed after: never through a link at its
    /// end, and never waiting for a pipe's writer.
    package static func reading<T>(_ path: [UInt8], _ body: (Reading) -> T) -> Result<T, Failure> {
        guard !path.contains(0) else { return .failure(Failure(code: EINVAL)) }
        let descriptor = terminated(path) { open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) }
        guard descriptor >= 0 else { return .failure(Failure(code: errno)) }
        defer { close(descriptor) }
        return .success(body(Reading(descriptor: descriptor)))
    }

    /// What `path` is: what it leads to when `following`, else the path itself.
    package static func node(_ path: [UInt8], following: Bool) -> Result<Node, Failure> {
        guard !path.contains(0) else { return .failure(Failure(code: EINVAL)) }
        return terminated(path) { name in
            var status = stat()
            return (following ? stat(name, &status) : lstat(name, &status)) == 0 ? .success(Node(status)) : .failure(Failure(code: errno))
        }
    }

    /// The entries of folder `path`, at most `limit` of them, and whether it holds more; an entry
    /// gone between the folder's read and its own is left out.
    package static func entries(of path: [UInt8], limit: Int) -> Result<(entries: [Entry], truncated: Bool), Failure> {
        guard !path.contains(0) else { return .failure(Failure(code: EINVAL)) }
        guard let folder = terminated(path, opendir) else { return .failure(Failure(code: errno)) }
        defer { closedir(folder) }
        let descriptor = dirfd(folder)
        var entries: [Entry] = []
        while let next = readdir(folder) {
            let name = withUnsafeBytes(of: &next.pointee.d_name) { Array($0.prefix { $0 != 0 }) }
            guard name != [dot], name != [dot, dot] else { continue }
            guard entries.count < limit else { return .success((entries, true)) }
            guard case let .success(own) = at(descriptor, name, flags: AT_SYMLINK_NOFOLLOW) else { continue }
            entries.append(Entry(name: name, node: own, target: own.kind == .link ? at(descriptor, name, flags: 0) : nil))
        }
        return .success((entries, false))
    }

    private static let slash: UInt8 = 0x2F
    private static let dot: UInt8 = 0x2E
    /// The most links one path is resolved through, as the system's own bound.
    private static let maxLinks = 40

    private static func steps(_ path: [UInt8]) -> [[UInt8]] {
        path.split(separator: slash).map(Array.init)
    }

    /// Where link `path` leads, as it is written.
    private static func link(_ path: [UInt8]) -> Result<[UInt8], Failure> {
        terminated(path) { name in
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let count = readlink(name, &buffer, buffer.count)
            guard count >= 0 else { return .failure(Failure(code: errno)) }
            return .success(buffer.prefix(count).map { UInt8(bitPattern: $0) })
        }
    }

    private static func at(_ folder: Int32, _ name: [UInt8], flags: Int32) -> Result<Node, Failure> {
        terminated(name) { name in
            var status = stat()
            return fstatat(folder, name, &status, flags) == 0 ? .success(Node(status)) : .failure(Failure(code: errno))
        }
    }

    private static func terminated<T>(_ bytes: [UInt8], _ body: (UnsafePointer<CChar>) -> T) -> T {
        (bytes + [0]).withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { body($0.baseAddress!) }
        }
    }
}
