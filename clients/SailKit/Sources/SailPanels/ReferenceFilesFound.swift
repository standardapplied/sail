import Foundation
import SailAPI
import SailSession

/// A thread's files as the `@` list reaches them (WIRE.md 4k, 4zg): where its files connection stands, the files whose paths hold
/// typed words, and the store's word of its computer, which opens a connection the stop ended once it runs again. One visit is
/// ``ThreadFilesVisit``; a test's is a fake.
@MainActor
public protocol ReferenceFilesVisit: AnyObject {
    var connection: ThreadFilesVisit.Connection { get }
    /// The files whose path holds every typed word, closest first, at most `cap`, each as a reference names it; nothing while the
    /// connection is not open.
    func findReferences(_ typed: String, cap: Int) async -> [ReferenceFile]
    func told(_ computer: ChannelThread.Computer?)
}

extension ThreadFilesVisit: ReferenceFilesVisit {
    /// What Find finds, its folders and any path the server would refuse to refer to left out.
    public func findReferences(_ typed: String, cap: Int) async -> [ReferenceFile] {
        await find(typed, cap: cap).compactMap(ReferenceFile.init(found:))
    }
}

extension ReferenceFile {
    /// The names a reference's path may not hold anywhere, as the server refuses them: git's, and Sail's own.
    static let refusedNames: Set<Substring> = [".git", ".sail", ".sail-thread"]

    /// A file Find found as a reference names it: by its path under the computer's folder, marked where it changed in the thread's
    /// work; none for a folder, or a path the server would refuse (``workspacePath(_:)``).
    init?(found: FoundFile) {
        guard !found.isFolder, let path = Self.workspacePath(found.relative) else { return nil }
        self.init(path: path, changed: found.changed)
    }

    /// `relative` as a file reference's `id`, where the server takes it (WIRE.md 4zg, `requireSafeWorkspacePath`): relative to the
    /// workspace, at most 1024 bytes, no leading `/`, no `\`, no control characters, no empty, `.` or `..` part, and nothing
    /// under `.git`, `.sail` or `.sail-thread`. A refused one would refuse the whole message, so none is offered.
    public static func workspacePath(_ relative: String) -> String? {
        guard !relative.isEmpty, relative.utf8.count <= 1024, !relative.hasPrefix("/"), !relative.contains("\\") else { return nil }
        guard !relative.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        let safe = parts.allSatisfy { part in !part.isEmpty && part != "." && part != ".." && !refusedNames.contains(part) }
        return safe ? relative : nil
    }
}

extension ReferenceFiles {
    /// What the `@` list offers of a thread's files: nothing where the person is not its owner or its computer is not one the app
    /// knows (`facts` nil, ``SessionStore/computerFacts(of:)``); Start where it does not run, as its page offers Start for a computer
    /// none yet, stopped or failed, busy while it starts; while it runs, what was found for the words (`found`, nil until a find over
    /// an open connection answered), read meanwhile, or the connection's failure in its words.
    public static func offered(facts: ThreadComputerFacts?, connection: ThreadFilesVisit.Connection?, found: [ReferenceFile]?) -> ReferenceFiles {
        guard let facts else { return .absent }
        switch facts.state {
        case .running: break
        case .starting: return .stopped(starting: true)
        case .none, .stopped, .failed: return .stopped(starting: facts.start == .underWay)
        }
        switch connection {
        case .open?, .opening?, .reconnecting?: return found.map { .found($0) } ?? .reading
        // The store says it runs: its word opens the connection again.
        case .stopped?, nil: return .reading
        case let .lost(words)?, let .refused(words)?: return .failed(words)
        }
    }
}
