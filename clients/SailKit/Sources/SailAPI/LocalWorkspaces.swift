import Foundation
import Synchronization

/// A folder on this Mac listed as a workspace: opening it opens a shell there. Home is `~`.
public struct LocalWorkspace: Hashable, Sendable {
    /// Whether its folder is there for Sail, as last looked.
    public enum Presence: Hashable, Sendable {
        /// There as last looked, or not looked at yet: one inside a folder macOS guards is found
        /// until it is opened (``LocalWorkspaces/open(_:)``), so a shell is started in it only once
        /// opening it says it is there, never on a row's found alone.
        case found
        /// Gone: moved, deleted, or on a disk that is out.
        case notFound
        /// There, but Sail may not read it: `folder` is the one macOS asks about ("Documents"), and
        /// `privacy` whether this Mac's privacy keeps Sail out, which Settings may change, rather
        /// than the folder's own permissions. Its shells still open.
        case mayNotRead(String, privacy: Bool)
    }

    /// What its page offers.
    public enum Offer: Hashable, Sendable {
        case newShell, chooseFolder, remove, openSettings

        public var words: String {
            switch self {
            case .newShell: LocalWords.newShell
            case .chooseFolder: LocalWords.chooseFolder
            case .remove: LocalWords.remove
            case .openSettings: LocalWords.openSettings
            }
        }
    }

    /// Its folder, as listed: the workspace's identity.
    public let path: String
    /// Its name as the panel says it: Home for `~`, else the folder's name as Finder shows it, with
    /// as many of its parents before it as tell it from another of that name ("work/app").
    public let name: String
    /// Its folder as a person reads it, under the home as `~` ("~/workspace/sail").
    public let shownPath: String
    public let isHome: Bool
    public let presence: Presence

    /// What its row says after its name: Not found while its folder is gone.
    public var rowNote: String? {
        presence == .notFound ? LocalWords.notFound : nil
    }

    /// What its page says over its shells: Folder not found while gone; that Sail may not read it
    /// while it is closed to Sail.
    public var pageNote: String? {
        switch presence {
        case .found: nil
        case .notFound: LocalWords.folderNotFound
        case let .mayNotRead(folder, _): LocalWords.mayNotRead(folder)
        }
    }

    /// What its page offers: New Shell while its folder is there, with Open Settings while this
    /// Mac's privacy keeps Sail out; while gone, Choose Folder and Remove, and Home neither.
    public var offers: [Offer] {
        switch presence {
        case .found: [.newShell]
        case let .mayNotRead(_, privacy): privacy ? [.newShell, .openSettings] : [.newShell]
        case .notFound: isHome ? [] : [.chooseFolder, .remove]
        }
    }
}

/// This Mac's workspaces, its one list: Home first, always there, then the folders the person
/// added, A to Z by name. The same folder, however its path is spelled or linked, is listed once:
/// adding it again chooses it. Each change is kept in this Mac's defaults at once, as paths alone.
///
/// Every look at the disk runs on a thread of its own, one at a time per folder, never the main one
/// or a shared pool (Swift's, or Dispatch's, which busy work can hold for seconds, so a look waiting
/// there for a thread would be taken for a disk that does not answer). Each is waited for at most
/// ``patience``: a disk that does not answer (a network one gone) leaves its workspace as last
/// looked, is asked again only once that look returns, and holds no other look; adding or choosing
/// a folder looks at that folder alone. What a look found is taken on the main thread. A folder inside one macOS asks the person about
/// (``isGuarded(_:home:)``) is looked at only once the person opens its workspace, so the list never
/// brings up macOS's question by itself: until then it is listed as found.
@MainActor
public final class LocalWorkspaces {
    /// Why a path was not added, in words a person reads.
    public enum Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        case notAPath(String)
        case notFound(String)
        case notAFolder(String)
        case notPermitted(String)
        case wholeDisk(String)
        case noAnswer(String)

        public var description: String {
            switch self {
            case let .notAPath(path): "\(path) is not a folder’s path."
            case let .notFound(path): "No folder at \(path)."
            case let .notAFolder(path): "\(path) is not a folder."
            case let .notPermitted(name): LocalWords.mayNotRead(name)
            case let .wholeDisk(name): LocalWords.wholeDisk(name)
            case let .noAnswer(path): "\(path) did not answer."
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

    /// What one look at a folder found: whether it is there, what it is, and its path's names as
    /// Finder shows them.
    struct Look: Sendable {
        let presence: LocalWorkspace.Presence
        let node: LocalDisk.Node?
        let parts: [String]
    }

    /// Where the paths added are kept in this Mac's defaults.
    public static let key = "localWorkspaces"
    /// How long one look at a folder is waited for.
    nonisolated public static let patience = Duration.seconds(2)
    /// The folders of the home macOS asks the person about before an app reads inside them.
    nonisolated static let guarded = ["Desktop", "Documents", "Downloads"]

    public let home: String
    /// Home, then the rest A to Z.
    public private(set) var all: [LocalWorkspace] = []
    private let defaults: UserDefaults
    /// What each folder was when last looked, and which look said so: a later look's word stands.
    private var looks: [String: (asked: Int, look: Look)] = [:]
    private var looksAsked = 0
    /// The workspaces inside a guarded folder the person opened or chose: only these are looked at.
    private var opened: Set<String> = []
    /// Runs a look at a folder off the main thread and every shared pool.
    private let run: @Sendable (String, @escaping @Sendable () -> Void) -> Void
    /// Ends when a look at a folder has been waited for long enough.
    private let patience: @Sendable (String) async -> Void
    /// The folders a look is under way at: none is asked again until its look returns.
    nonisolated private let busy = Mutex<Set<String>>([])

    /// This Mac's workspaces with `home` the person's home folder by its real path, the added ones
    /// read from `defaults`: a path kept that is not absolute, is `/` or the home, or is listed
    /// already is passed over, as is anything kept there that is not a path. Nothing is looked at
    /// until ``refresh()``.
    public convenience init(home: String, defaults: UserDefaults) {
        self.init(home: home, defaults: defaults, run: { _, look in Thread(block: look).start() }) { _ in try? await Task.sleep(for: Self.patience) }
    }

    package init(home: String, defaults: UserDefaults, run: @escaping @Sendable (String, @escaping @Sendable () -> Void) -> Void, patience: @escaping @Sendable (String) async -> Void) {
        self.home = home
        self.defaults = defaults
        self.run = run
        self.patience = patience
        rebuild()
    }

    /// The paths kept, as listed: Home is never kept.
    private var kept: [String] {
        var seen: Set<String> = [home]
        return (defaults.array(forKey: Self.key) ?? []).compactMap { $0 as? String }.filter { Self.isPath($0) && $0 != "/" && seen.insert($0).inserted }
    }

    private func keep(_ paths: [String]) {
        defaults.set(paths, forKey: Self.key)
    }

    /// The paths a look may look at: Home, and each added one outside a guarded folder or opened.
    private var lookable: [String] {
        [home] + kept.filter { !Self.isGuarded($0, home: home) || opened.contains($0) }
    }

    public var homeWorkspace: LocalWorkspace {
        all[0]
    }

    public func workspace(_ path: String) -> LocalWorkspace? {
        all.first { $0.path == path }
    }

    /// The workspace a shell opened in `folder`, by its real path as Sail started the shell there, is
    /// in: the deepest one holding it, else Home.
    public func holder(of folder: String) -> LocalWorkspace {
        all.filter { folder == $0.path || folder.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count } ?? homeWorkspace
    }

    /// Looks at every folder it may again: a gone one says Not found, one come back is found again,
    /// one closed to Sail says so, one that does not answer stays as it was. True when anything
    /// shown changed.
    @discardableResult
    public func refresh() async -> Bool {
        let asking = ask()
        return take(await looked(at: lookable), asked: asking)
    }

    /// The person opened workspace `path`, its page or a shell in it: it is looked at now and from
    /// now on, even inside a guarded folder, where macOS may ask the person first. Nil when it is
    /// not listed.
    @discardableResult
    public func open(_ path: String) async -> LocalWorkspace? {
        guard workspace(path) != nil else { return nil }
        opened.insert(path)
        let asking = ask()
        take(await looked(at: [path]), asked: asking)
        return workspace(path)
    }

    /// Adds folder `path`, or chooses the workspace already listing that folder, as the disk is now.
    public func add(_ path: String) async throws(Refusal) -> Added {
        let (real, look, listed) = try await chosen(path).get()
        if let listed { return .chosen(listed) }
        keep(kept + [real])
        return .added(taken(real, look))
    }

    /// Workspace `path`, one added, now lists folder `to` in its place (Choose Folder on a gone one's
    /// page), unless another lists that folder already, which is chosen and `path` left as it was.
    /// Nil for Home, or a path not listed: neither has a folder to choose.
    public func move(_ path: String, to: String) async throws(Refusal) -> Added? {
        let chosen = await chosen(to)
        guard kept.contains(path) else { return nil }
        let (real, look, listed) = try chosen.get()
        if let listed, listed.path != path { return .chosen(listed) }
        keep(kept.map { $0 == path ? real : $0 })
        return .added(taken(real, look))
    }

    /// Takes workspace `path` off the list, leaving its folder as it is; false for Home, or one not listed.
    @discardableResult
    public func remove(_ path: String) -> Bool {
        guard kept.contains(path) else { return false }
        keep(kept.filter { $0 != path })
        opened.remove(path)
        looks[path] = nil
        rebuild()
        return true
    }

    /// Folder `path` resolved and looked at, and the workspace listing that folder as the disk is
    /// now: by its path, or by its node, each workspace whose last look held that node looked at
    /// again. Nothing else is looked at, so a disk that does not answer elsewhere holds no choice.
    private func chosen(_ path: String) async -> Result<(path: String, look: Look, listed: LocalWorkspace?), Refusal> {
        let asking = ask(), home = home
        guard let chosen = await answer(path, { Self.folder(at: path, home: home) }) else { return .failure(.noAnswer(Self.said(Self.shown(path, home: home)))) }
        let real: String, look: Look
        switch chosen {
        case let .failure(refusal): return .failure(refusal)
        case let .success(found): (real, look) = found
        }
        let holds = { (path: String) in self.looks[path]?.look.node.map { look.node?.isSame(as: $0) == true } == true }
        let same = all.map(\.path).filter { $0 != real && holds($0) }
        var fresh = await looked(at: same)
        fresh[real] = look
        take(fresh, asked: asking)
        return .success((real, look, workspace(real) ?? all.first { same.contains($0.path) && holds($0.path) }))
    }

    /// Each of `paths` looked at side by side: what those that answered found.
    private func looked(at paths: [String]) async -> [String: Look] {
        let home = home
        return await withTaskGroup(of: (String, Look?).self) { group in
            for path in paths {
                group.addTask { await (path, self.answer(path) { Self.looked(path, home: home) }) }
            }
            var found: [String: Look] = [:]
            for await (path, look) in group {
                found[path] = look
            }
            return found
        }
    }

    /// What `work` finds of folder `path`, run by ``run`` and waited for until ``patience`` for it
    /// ends: nil when it has not returned by then, or while an earlier look at `path` has not. A
    /// look's answer is given before its patience is cancelled, since a patience cancelled ends.
    private func answer<T: Sendable>(_ path: String, _ work: @escaping @Sendable () -> T) async -> T? {
        guard busy.withLock({ $0.insert(path).inserted }) else { return nil }
        let run = run, patience = patience
        return await withCheckedContinuation { waiting in
            let once = Once(waiting)
            let waited = Task {
                await patience(path)
                once.give(nil)
            }
            run(path) { [self] in
                let found = work()
                busy.withLock { _ = $0.remove(path) }
                once.give(found)
                waited.cancel()
            }
        }
    }

    /// Folder `real`, just kept, as listed: chosen by the person, so looked at from now on.
    private func taken(_ real: String, _ look: Look) -> LocalWorkspace {
        opened.insert(real)
        take([real: look], asked: ask())
        return workspace(real)!
    }

    private func ask() -> Int {
        looksAsked += 1
        return looksAsked
    }

    /// What look `asking` found, each folder's taken unless a later look's word is held already,
    /// and the list built again: true when it changed.
    @discardableResult
    func take(_ fresh: [String: Look], asked asking: Int) -> Bool {
        for (path, look) in fresh where looks[path].map({ $0.asked < asking }) ?? true {
            looks[path] = (asking, look)
        }
        return rebuild()
    }

    /// The list built again from the paths kept and what was last looked: true when it changed.
    @discardableResult
    private func rebuild() -> Bool {
        let paths = [home] + kept
        let parts = Dictionary(uniqueKeysWithValues: paths.map { ($0, looks[$0]?.look.parts ?? $0.split(separator: "/").map(String.init)) })
        let names = Self.names(parts, home: home)
        let listed = paths.map { path in
            LocalWorkspace(path: path, name: names[path]!, shownPath: Self.shown(path, home: home), isHome: path == home, presence: looks[path]?.look.presence ?? .found)
        }
        let sorted = [listed[0]] + listed.dropFirst().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        defer { all = sorted }
        return sorted != all
    }

    /// Folder `path` looked at.
    nonisolated static func looked(_ path: String, home: String) -> Look {
        look(LocalDisk.node(Array(path.utf8), following: true), at: path, home: home)
    }

    /// What `found`, a look at folder `path`, says of it: a folder is there, one Sail may not read
    /// is there and closed, anything else is gone.
    nonisolated static func look(_ found: Result<LocalDisk.Node, LocalDisk.Failure>, at path: String, home: String) -> Look {
        let presence: LocalWorkspace.Presence, node: LocalDisk.Node?
        switch found {
        case let .success(found) where found.kind == .folder: (presence, node) = (.found, found)
        case let .failure(failure) where failure.notPermitted: (presence, node) = (.mayNotRead(asked(about: path, home: home), privacy: failure.privacy), nil)
        default: (presence, node) = (.notFound, nil)
        }
        return Look(presence: presence, node: node, parts: displayed(path))
    }

    /// Folder `path` resolved, and what it is.
    nonisolated static func folder(at path: String, home: String) -> Result<(path: String, look: Look), Refusal> {
        let shown = said(shown(path, home: home))
        guard isPath(path) else { return .failure(.notAPath(shown)) }
        switch LocalDisk.real(Array(path.utf8)).flatMap({ real in LocalDisk.node(real, following: true).map { (real, $0) } }) {
        case let .failure(failure):
            return .failure(failure.notPermitted ? .notPermitted(asked(about: path, home: home)) : .notFound(shown))
        case let .success((_, node)) where node.kind != .folder:
            return .failure(.notAFolder(shown))
        case let .success((real, _)) where real == [0x2F]:
            return .failure(.wholeDisk(FileManager.default.displayName(atPath: "/")))
        case let .success((real, node)):
            let path = String(decoding: real, as: UTF8.self)
            return .success((path, Look(presence: .found, node: node, parts: displayed(path))))
        }
    }

    nonisolated private static func isPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\u{0}")
    }

    /// `path` as words may say it: a control character, a NUL among them, said as �.
    nonisolated private static func said(_ path: String) -> String {
        String(String.UnicodeScalarView(path.unicodeScalars.map { $0.properties.generalCategory == .control ? "\u{FFFD}" : $0 }))
    }

    /// `path` under `home` as `~`, else as it is.
    nonisolated public static func shown(_ path: String, home: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// Whether `path` is, or lies inside, a folder macOS asks the person about before an app looks
    /// inside: the home's Desktop, Documents, Downloads or Library (iCloud Drive, other apps' data),
    /// or any disk but the start-up one, under /Volumes. A network or FUSE disk mounted elsewhere is
    /// looked at as any folder; one that hangs holds only its own look.
    nonisolated static func isGuarded(_ path: String, home: String) -> Bool {
        path.hasPrefix("/Volumes/") || (guarded + ["Library"]).contains { path == home + "/" + $0 || path.hasPrefix(home + "/" + $0 + "/") }
    }

    /// The folder macOS asks the person about when Sail may not read `path`: the guarded folder of
    /// the home holding it ("Documents"), else its own, as Finder names it.
    nonisolated public static func asked(about path: String, home: String) -> String {
        let first = path.hasPrefix(home + "/") ? path.dropFirst(home.count + 1).split(separator: "/").first.map(String.init) : nil
        return first.flatMap { guarded.contains($0) ? $0 : nil } ?? FileManager.default.displayName(atPath: path)
    }

    /// `path`'s names, its own last, as Finder shows each.
    nonisolated private static func displayed(_ path: String) -> [String] {
        var parts: [String] = []
        var at = path
        while at != "/", !at.isEmpty {
            parts.insert(FileManager.default.displayName(atPath: at), at: 0)
            at = (at as NSString).deletingLastPathComponent
        }
        return parts
    }

    /// Each path's name from its `parts`: Home for `home`; else its own, and while another's ends the
    /// same, Finder's way, case aside, as many of its parents as tell them apart (and a folder named
    /// Home says its parent).
    nonisolated static func names(_ parts: [String: [String]], home: String) -> [String: String] {
        func folded(_ parts: ArraySlice<String>) -> [String] {
            parts.map { $0.lowercased() }
        }
        var names = [home: LocalWords.home]
        let others = parts.filter { $0.key != home }
        for (path, own) in others {
            var depth = 1
            while depth < own.count, others.contains(where: { $0.key != path && folded($0.value.suffix(depth)) == folded(own.suffix(depth)) })
                || (depth == 1 && own.last?.lowercased() == LocalWords.home.lowercased()) {
                depth += 1
            }
            names[path] = own.suffix(depth).joined(separator: "/")
        }
        return names
    }
}

/// A look's waiter, resumed by whichever comes first: the look's answer, or its patience ending.
private final class Once<T: Sendable>: Sendable {
    private let waiting: Mutex<CheckedContinuation<T?, Never>?>

    init(_ waiting: CheckedContinuation<T?, Never>) {
        self.waiting = Mutex(waiting)
    }

    func give(_ answer: T?) {
        waiting.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }?.resume(returning: answer)
    }
}
