import Foundation

/// A folder on this Mac listed as a workspace: opening it opens a shell there. Home is `~`.
public struct LocalWorkspace: Hashable, Sendable {
    /// Its folder, as listed: the workspace's identity.
    public let path: String
    /// Its name as the panel says it: Home for `~`, else the folder's name as Finder shows it, with
    /// as many of its parents before it as tell it from another of that name ("work/app").
    public let name: String
    /// Its folder as a person reads it, under the home as `~` ("~/workspace/sail").
    public let shownPath: String
    public let isHome: Bool
    /// Its folder was there when last looked: a gone one's row says Not found.
    public let found: Bool
}

/// Where the paths of the workspaces added are kept: the app's preferences on this Mac, never sent
/// anywhere.
public protocol LocalWorkspaceStore: AnyObject {
    var paths: [String] { get set }
}

/// This Mac's workspaces: Home first, always there, then the folders the person added, A to Z by
/// name. The same folder, however its path is spelled or linked, is listed once: adding it again
/// chooses it. Each change is kept in its store at once.
public struct LocalWorkspaces {
    /// Why a path was not added, in words a person reads.
    public enum Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        case notAPath(String)
        case notFound(String)
        case notAFolder(String)
        case notPermitted(String)

        public var description: String {
            switch self {
            case let .notAPath(path): "\(path) is not a folder’s path."
            case let .notFound(path): "No folder at \(path)."
            case let .notAFolder(path): "\(path) is not a folder."
            case let .notPermitted(name): LocalWords.mayNotRead(name)
            }
        }
    }

    /// What adding a folder did: listed it, or chose the workspace that already lists it.
    public enum Added: Equatable, Sendable {
        case added(LocalWorkspace)
        case chosen(LocalWorkspace)

        public var workspace: LocalWorkspace {
            switch self {
            case let .added(workspace), let .chosen(workspace): workspace
            }
        }
    }

    public let home: String
    /// Home, then the rest A to Z.
    public private(set) var all: [LocalWorkspace] = []
    private let store: any LocalWorkspaceStore
    /// What each folder found was, last looked: how the same folder is known by another path.
    private var nodes: [String: LocalDisk.Node] = [:]

    /// This Mac's workspaces with `home` the person's home folder, the added ones read from `store`:
    /// a path kept that is not absolute, is the home or is listed already is passed over.
    public init(home: String, store: any LocalWorkspaceStore) {
        self.home = Self.resolved(home) ?? home
        self.store = store
        refresh()
    }

    /// The paths kept, as listed: Home is never kept.
    private var kept: [String] {
        var seen: Set<String> = [home]
        return store.paths.filter { Self.isPath($0) && seen.insert($0).inserted }
    }

    public var homeWorkspace: LocalWorkspace {
        all[0]
    }

    public func workspace(_ path: String) -> LocalWorkspace? {
        all.first { $0.path == path }
    }

    /// The workspace a shell opened in `folder` is in: the deepest one holding it, else Home.
    public func holder(of folder: String) -> LocalWorkspace {
        all.filter { folder == $0.path || folder.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }.max { $0.path.count < $1.path.count } ?? homeWorkspace
    }

    /// Adds folder `path`, or chooses the workspace already listing that folder.
    public mutating func add(_ path: String) throws(Refusal) -> Added {
        let real = try folder(at: path)
        if let listed = listing(real.path, real.node) { return .chosen(listed) }
        store.paths = kept + [real.path]
        refresh()
        return .added(workspace(real.path)!)
    }

    /// Workspace `path` now lists folder `to` in its place (Choose Folder on a gone one's page),
    /// unless another lists that folder already, which is chosen and `path` left as it was.
    public mutating func move(_ path: String, to: String) throws(Refusal) -> Added {
        precondition(kept.contains(path), "only a workspace added moves to another folder, and \(path) is not one")
        let real = try folder(at: to)
        if let listed = listing(real.path, real.node), listed.path != path { return .chosen(listed) }
        store.paths = kept.map { $0 == path ? real.path : $0 }
        refresh()
        return .added(workspace(real.path)!)
    }

    /// Takes workspace `path` off the list, leaving its folder as it is; false for Home, or one not listed.
    @discardableResult
    public mutating func remove(_ path: String) -> Bool {
        guard path != home, kept.contains(path) else { return false }
        store.paths = kept.filter { $0 != path }
        refresh()
        return true
    }

    /// Looks at every folder again: a gone one says Not found, and one come back is found again.
    /// True when anything shown changed.
    @discardableResult
    public mutating func refresh() -> Bool {
        let paths = [home] + kept
        nodes = [:]
        for path in paths {
            if case let .success(node) = LocalDisk.node(Array(path.utf8), following: true), node.kind == .folder { nodes[path] = node }
        }
        let names = Self.names(of: paths, home: home)
        let listed = paths.map { path in
            LocalWorkspace(path: path, name: names[path]!, shownPath: Self.shown(path, home: home), isHome: path == home, found: nodes[path] != nil)
        }
        let sorted = [listed[0]] + listed.dropFirst().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let changed = sorted != all
        all = sorted
        return changed
    }

    /// The workspace listing folder `path`, whose node is `node`: by that path, or by the same node
    /// reached by another.
    private func listing(_ path: String, _ node: LocalDisk.Node) -> LocalWorkspace? {
        all.first { workspace in workspace.path == path || nodes[workspace.path]?.isSame(as: node) == true }
    }

    /// Folder `path` resolved, and what it is.
    private func folder(at path: String) throws(Refusal) -> (path: String, node: LocalDisk.Node) {
        let shown = Self.shown(path, home: home)
        guard Self.isPath(path) else { throw .notAPath(shown) }
        switch LocalDisk.real(Array(path.utf8)).flatMap({ real in LocalDisk.node(real, following: true).map { (real, $0) } }) {
        case let .failure(failure):
            throw failure.notPermitted ? .notPermitted(FileManager.default.displayName(atPath: path)) : .notFound(shown)
        case let .success((_, node)) where node.kind != .folder:
            throw .notAFolder(shown)
        case let .success((real, node)):
            return (String(decoding: real, as: UTF8.self), node)
        }
    }

    private static func isPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\u{0}")
    }

    private static func resolved(_ path: String) -> String? {
        guard isPath(path), case let .success(bytes) = LocalDisk.real(Array(path.utf8)) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// `path` under `home` as `~`, else as it is.
    public static func shown(_ path: String, home: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// Each path's name: Home for `home`; else its folder's name as Finder shows it, and while
    /// others share it, as many of its parents as tell them apart (Home keeps its own).
    static func names(of paths: [String], home: String) -> [String: String] {
        let finder = FileManager.default
        func parts(_ path: String) -> [String] {
            var parts: [String] = []
            var at = path
            while at != "/", !at.isEmpty {
                parts.insert(finder.displayName(atPath: at), at: 0)
                at = (at as NSString).deletingLastPathComponent
            }
            return parts
        }
        var names = [home: LocalWords.home]
        let others = paths.filter { $0 != home }
        let components = Dictionary(uniqueKeysWithValues: others.map { ($0, parts($0)) })
        for path in others {
            let own = components[path]!
            var depth = 1
            while depth < own.count, (others.contains { $0 != path && components[$0]!.suffix(depth) == own.suffix(depth) } || (depth == 1 && own.last == LocalWords.home)) {
                depth += 1
            }
            names[path] = own.isEmpty ? "/" : own.suffix(depth).joined(separator: "/")
        }
        return names
    }
}
