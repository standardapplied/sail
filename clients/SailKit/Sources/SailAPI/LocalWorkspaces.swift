import Foundation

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
/// adding it again chooses it. Each change is kept in this Mac's defaults at once, as paths alone,
/// and said through ``onChange``.
///
/// Every look at the disk runs on a thread of its own, never the main one or a shared pool, and is
/// taken on the main thread the moment it answers, however late. A path is looked at once at a
/// time: a call for a path whose look is under way waits for that look, so a disk that does not
/// answer (a network one gone) holds one thread and the calls about it, and nothing else. A
/// folder inside one macOS asks the person about (``isGuarded(_:in:)``) is looked at only once
/// the person opens its workspace, so the list never brings up macOS's question by itself: until
/// then it is listed as found.
@MainActor
public final class LocalWorkspaces {
    /// Why a path was not added, in words a person reads.
    public enum Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        case notAPath(String)
        case notFound(String)
        case notAFolder(String)
        case notPermitted(String)
        case wholeDisk(String)

        public var description: String {
            switch self {
            case let .notAPath(path): "\(path) is not a folder’s path."
            case let .notFound(path): "No folder at \(path)."
            case let .notAFolder(path): "\(path) is not a folder."
            case let .notPermitted(name): LocalWords.mayNotRead(name)
            case let .wholeDisk(name): LocalWords.wholeDisk(name)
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

    /// What one look at a path found: where it leads by its real path, what is there or why
    /// nothing is, whether it is there as a folder, and its names as Finder shows them.
    struct Look: Sendable {
        let real: String
        let found: Result<LocalDisk.Node, LocalDisk.Failure>
        let presence: LocalWorkspace.Presence
        let parts: [String]

        /// The folder there, as a folder's identity is matched.
        var node: LocalDisk.Node? {
            presence == .found ? try? found.get() : nil
        }
    }

    /// Where the paths added are kept in this Mac's defaults.
    public static let key = "localWorkspaces"
    /// The folders of the home macOS names when it asks the person about them.
    nonisolated static let guarded = ["Desktop", "Documents", "Downloads"]

    /// The person's home folder, by its real path.
    public let home: String
    /// Home, then the rest A to Z.
    public private(set) var all: [LocalWorkspace] = []
    /// Called on the main thread each time ``all`` changes, whatever changed it: a look answering,
    /// late or not, or the person adding, moving or removing a workspace. A look under way holds
    /// this list until it answers, so its answer may still be said after the app lets the list go.
    public var onChange: () -> Void = {}
    private let defaults: UserDefaults
    /// What each path was when last looked.
    private var looks: [String: Look] = [:]
    /// The workspaces inside a guarded folder the person opened or chose: only these are looked at.
    private var opened: Set<String> = []
    /// Runs a look at a folder off the main thread and every shared pool.
    private let run: @Sendable (String, @escaping @Sendable () -> Void) -> Void
    /// The looks under way, by the path each looks at: a call for one of these waits for it.
    private var underWay: [String: Task<Look, Never>] = [:]

    /// This Mac's workspaces with `home` the person's home folder, resolved here to its real path,
    /// the added ones read from `defaults`: a path kept is taken in its plain spelling (no empty,
    /// `.` or `..` part), and one that is not absolute, is `/` or the home, or is listed already is
    /// passed over, as is anything kept there that is not a path. Nothing else is looked at until
    /// ``refresh()``.
    public convenience init(home: String = NSHomeDirectory(), defaults: UserDefaults) {
        self.init(home: home, defaults: defaults) { _, look in Thread(block: look).start() }
    }

    /// The same, each look run by `run`: on a thread of its own, or when a test says.
    init(home: String, defaults: UserDefaults, run: @escaping @Sendable (String, @escaping @Sendable () -> Void) -> Void) {
        self.home = Self.real(home)
        self.defaults = defaults
        self.run = run
        rebuild()
    }

    /// Folder `path` by its real path, every link resolved and each name as the disk spells it, as
    /// the list keeps folders and ``holder(of:)`` compares them; `path` itself where it leads nowhere.
    nonisolated public static func real(_ path: String) -> String {
        (try? LocalDisk.real(Array(path.utf8)).get()).map { String(decoding: $0, as: UTF8.self) } ?? path
    }

    /// The paths kept, as listed: Home is never kept.
    private var kept: [String] {
        var seen: Set<String> = [home]
        return (defaults.array(forKey: Self.key) ?? []).compactMap { $0 as? String }.filter(Self.isPath).map(Self.lexical).filter { $0 != "/" && seen.insert($0).inserted }
    }

    private func keep(_ paths: [String]) {
        defaults.set(paths, forKey: Self.key)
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
        Self.holder(of: folder, in: all) ?? homeWorkspace
    }

    /// The workspace of `workspaces`, Home first, that a shell opened in `folder` is in: the deepest
    /// one holding it, else the first; nil when there are none.
    nonisolated public static func holder(of folder: String, in workspaces: [LocalWorkspace]) -> LocalWorkspace? {
        workspaces.filter { folder == $0.path || folder.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count } ?? workspaces.first
    }

    /// Looks at Home and each added folder outside a guarded one or opened again, side by side,
    /// each answer taken as it comes: a gone one says Not found, one come back is found again, one
    /// closed to Sail says so. Returns once every look has answered; one that does not answer holds
    /// this call alone.
    public func refresh() async {
        let guarded = Self.guardedFolders(home: home)
        await looked(at: [home] + kept.filter { !Self.isGuarded($0, in: guarded) || opened.contains($0) })
    }

    /// The person opened workspace `path`, its page or a shell in it: it is looked at now and from
    /// now on, even inside a guarded folder, where macOS may ask the person first, and this waits
    /// for that look, however long the person takes. Nil when it is not listed.
    @discardableResult
    public func open(_ path: String) async -> LocalWorkspace? {
        guard workspace(path) != nil else { return nil }
        opened.insert(path)
        await looked(at: [path])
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
        rebuild()
        return true
    }

    /// Folder `path` resolved and looked at, and the workspace listing that folder as the disk is
    /// now: by its path, or by its node, each workspace whose last look held that node looked at
    /// again. Nothing else is looked at.
    private func chosen(_ path: String) async -> Result<(path: String, look: Look, listed: LocalWorkspace?), Refusal> {
        guard Self.isPath(path) else { return .failure(.notAPath(Self.said(Self.shown(path, home: home)))) }
        let look = await looked(at: [path])[0]
        let real: String
        switch Self.folder(look, at: path, home: home) {
        case let .failure(refusal): return .failure(refusal)
        case let .success(found): real = found
        }
        take(look, for: real)
        let holds = { (path: String) in self.looks[path]?.node.map { look.node?.isSame(as: $0) == true } == true }
        let same = all.map(\.path).filter { $0 != real && holds($0) }
        await looked(at: same)
        return .success((real, look, workspace(real) ?? all.first { same.contains($0.path) && holds($0.path) }))
    }

    /// Each of `paths` looked at side by side, a look under way waited for rather than asked again:
    /// what each found, once all have answered.
    @discardableResult
    private func looked(at paths: [String]) async -> [Look] {
        var found: [Look] = []
        for look in paths.map({ underWay[$0] ?? started($0) }) {
            await found.append(look.value)
        }
        return found
    }

    /// A look at folder `path` started on ``run``: what it finds is taken the moment it answers,
    /// whoever still waits for it.
    private func started(_ path: String) -> Task<Look, Never> {
        let home = home, run = run
        let look = Task {
            let found = await withCheckedContinuation { answered in
                run(path) { answered.resume(returning: Self.looked(path, home: home)) }
            }
            underWay[path] = nil
            take(found, for: path)
            return found
        }
        underWay[path] = look
        return look
    }

    /// Folder `real`, just kept, as listed: chosen by the person, so looked at from now on.
    private func taken(_ real: String, _ look: Look) -> LocalWorkspace {
        opened.insert(real)
        take(look, for: real)
        return workspace(real)!
    }

    /// What a look found taken for `path`: only a listed path's is ever read.
    private func take(_ look: Look, for path: String) {
        looks[path] = look
        rebuild()
    }

    /// The list built again from the paths kept and what was last looked, and said when it changed.
    private func rebuild() {
        let paths = [home] + kept
        let parts = Dictionary(uniqueKeysWithValues: paths.map { ($0, looks[$0]?.parts ?? $0.split(separator: "/").map(String.init)) })
        let names = Self.names(parts, home: home)
        let listed = paths.map { path in
            LocalWorkspace(path: path, name: names[path]!, shownPath: Self.shown(path, home: home), isHome: path == home, presence: looks[path]?.presence ?? .found)
        }
        let sorted = [listed[0]] + listed.dropFirst().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard sorted != all else { return }
        all = sorted
        onChange()
    }

    /// Path `path` looked at: resolved, and what it leads to.
    nonisolated static func looked(_ path: String, home: String) -> Look {
        look(LocalDisk.real(Array(path.utf8)).flatMap { real in LocalDisk.node(real, following: true).map { (real, $0) } }, at: path, home: home)
    }

    /// What `found`, a look at path `path`, says of it: a folder is there, one Sail may not read is
    /// there and closed, anything else is gone.
    nonisolated static func look(_ found: Result<(real: [UInt8], node: LocalDisk.Node), LocalDisk.Failure>, at path: String, home: String) -> Look {
        let presence: LocalWorkspace.Presence = switch found {
        case let .success(found) where found.node.kind == .folder: .found
        case let .failure(failure) where failure.notPermitted: .mayNotRead(asked(about: path, home: home), privacy: failure.privacy)
        default: .notFound
        }
        let real = (try? found.get()).map { String(decoding: $0.real, as: UTF8.self) } ?? path
        return Look(real: real, found: found.map { $0.node }, presence: presence, parts: displayed(real))
    }

    /// The folder `look`, a look at path `path`, found, by its real path, or why it is not added.
    nonisolated static func folder(_ look: Look, at path: String, home: String) -> Result<String, Refusal> {
        let shown = said(shown(path, home: home))
        switch look.found {
        case let .failure(failure):
            return .failure(failure.notPermitted ? .notPermitted(asked(about: path, home: home)) : .notFound(shown))
        case let .success(node) where node.kind != .folder:
            return .failure(.notAFolder(shown))
        case .success where look.real == "/":
            return .failure(.wholeDisk(FileManager.default.displayName(atPath: "/")))
        case .success:
            return .success(look.real)
        }
    }

    nonisolated private static func isPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\u{0}")
    }

    /// Absolute `path` as written, its `.` and `..` taken and no part empty: no link is resolved.
    nonisolated package static func lexical(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// `path` as words may say it: a control character, a NUL among them, said as �.
    nonisolated private static func said(_ path: String) -> String {
        String(String.UnicodeScalarView(path.unicodeScalars.map { $0.properties.generalCategory == .control ? "\u{FFFD}" : $0 }))
    }

    /// `path` under `home` as `~`, else as it is.
    nonisolated public static func shown(_ path: String, home: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// Whether real path `path` is, or lies inside, a folder macOS asks the person about before an
    /// app looks inside: one of `guarded` (``guardedFolders(home:)``), or any disk but the start-up
    /// one, under /Volumes. A network or FUSE disk mounted elsewhere is looked at as any folder; one
    /// that hangs holds only its own look.
    nonisolated static func isGuarded(_ path: String, in guarded: [String]) -> Bool {
        path.hasPrefix("/Volumes/") || guarded.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// The folders of `home` macOS asks the person about before an app looks inside them, the
    /// Desktop, Documents, Downloads and Library (iCloud Drive, other apps' data), by name alone:
    /// where a link among them leads is never looked up, as that lookup is on the disk it leads to,
    /// so a Documents that is a link guards nothing. Both the list and a listing guard by this alone.
    nonisolated package static func guardedFolders(home: String) -> [String] {
        (guarded + ["Library"]).map { home + "/" + $0 }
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
