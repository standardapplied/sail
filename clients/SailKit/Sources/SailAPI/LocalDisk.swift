#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation

/// This Mac's disk as its local workspaces and their files read it, and never write it: paths as
/// bytes, links resolved by the system, and every failure its `errno`.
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
            guard name != [0x2E], name != [0x2E, 0x2E] else { continue }
            guard entries.count < limit else { return .success((entries, true)) }
            guard case let .success(own) = at(descriptor, name, flags: AT_SYMLINK_NOFOLLOW) else { continue }
            entries.append(Entry(name: name, node: own, target: own.kind == .link ? at(descriptor, name, flags: 0) : nil))
        }
        return .success((entries, false))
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
