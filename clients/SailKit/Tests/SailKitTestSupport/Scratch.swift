import Foundation
import SailAPI

/// A folder a test makes under the system's temporary folder and removes when it is let go: its
/// path resolved, as the disk names it (`/private/var/…` on a Mac), so paths compare as answered.
public final class Scratch {
    public let path: String

    public init(_ name: String = #function) {
        let made = FileManager.default.temporaryDirectory.appending(path: "sail-\(name.prefix { $0.isLetter })-\(UUID().uuidString.prefix(8))")
        try! FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        guard case let .success(real) = LocalDisk.real(Array(made.path.utf8)) else { fatalError("\(made.path) was made and cannot be resolved") }
        path = String(decoding: real, as: UTF8.self)
    }

    deinit {
        allowEverything(path)
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Folder `relative` made under it, with its parents, and its path.
    @discardableResult
    public func folder(_ relative: String) -> String {
        let at = path + "/" + relative
        try! FileManager.default.createDirectory(atPath: at, withIntermediateDirectories: true)
        return at
    }

    /// File `relative` made under it holding `text`, and its path.
    @discardableResult
    public func file(_ relative: String, _ text: String = "") -> String {
        let at = path + "/" + relative
        try! FileManager.default.createDirectory(atPath: (at as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: URL(filePath: at))
        return at
    }

    /// A link at `relative` leading to `target`, and its path.
    @discardableResult
    public func link(_ relative: String, to target: String) -> String {
        let at = path + "/" + relative
        try! FileManager.default.createSymbolicLink(atPath: at, withDestinationPath: target)
        return at
    }

    /// Gives back every permission a test took away from `folder` and the folders in it, so it
    /// can be removed.
    private func allowEverything(_ folder: String) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
            let at = folder + "/" + name
            if case let .success(node) = LocalDisk.node(Array(at.utf8), following: false), node.kind == .folder { allowEverything(at) }
        }
    }
}

/// The workspaces' store as the tests keep it: in memory.
public final class MemoryStore: LocalWorkspaceStore {
    public var paths: [String] {
        didSet { writes += 1 }
    }

    /// How many times the paths were written.
    public private(set) var writes = 0

    public init(_ paths: [String] = []) {
        self.paths = paths
    }
}
