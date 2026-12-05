import Foundation
import SailTerminal

/// Keeps an app built from a release at the release of the control plane it is signed in to: the
/// two speak one terminal wire only within a release, so the server's version is the one that
/// counts, newer or older, never GitHub's newest. For a server at another version it fetches that
/// release's app over HTTPS and stages it only when the zip is the release's SHA-256 and the bundle
/// in it is a build of that release which ``Seams/trusted`` takes (on the Mac: valid, Developer ID,
/// the running app's own team and identifier). ``apply()`` puts the staged bundle in the installed
/// one's place in one swap. A build that is no release fetches nothing; a check that fails says
/// only what failed and how many bytes came, and is tried again at the next check.
@MainActor
public final class AppUpdate {
    /// What touches the network, the disk's tools and the code signature: the Mac's, or a test's.
    public struct Seams: Sendable {
        /// Downloads `url` into a file of its own, which the caller removes; throws on any failure,
        /// an HTTP status other than 200 among them.
        public var fetch: @Sendable (URL) async throws -> URL
        /// Unpacks the zip at the first URL into the folder at the second, as Finder does.
        public var unpack: @Sendable (URL, URL) async throws -> Void
        /// Whether the bundle at the URL is signed as the running app is.
        public var trusted: @Sendable (URL) -> Bool
        /// Says what came of a check: sizes and what failed, never a path or a name.
        public var log: @Sendable (String) -> Void

        public init(
            fetch: @escaping @Sendable (URL) async throws -> URL, unpack: @escaping @Sendable (URL, URL) async throws -> Void,
            trusted: @escaping @Sendable (URL) -> Bool, log: @escaping @Sendable (String) -> Void
        ) {
            self.fetch = fetch
            self.unpack = unpack
            self.trusted = trusted
            self.log = log
        }
    }

    /// Why a release's app was not staged.
    public enum Refusal: Error, Equatable {
        /// The zip's SHA-256 is not the one the release publishes, or that is no SHA-256.
        case digest
        /// The zip holds no `Sail.app` that is a build of the release.
        case notTheRelease
        /// The bundle's signature is not the running app's kind.
        case untrusted
    }

    /// Where every release's files are.
    public nonisolated static let releases = URL(string: "https://github.com/standardapplied/sail/releases/download")!
    /// The bundle a release's zip holds, and the key of its Info.plist that names its release.
    public nonisolated static let bundleName = "Sail.app", releaseKey = "SailRelease"

    /// The release this app is a build of; nil for any other build.
    public let own: String?
    /// The bundle the app runs from, which ``apply()`` replaces.
    public let installed: URL
    private let seams: Seams
    /// The bundle fetched, checked and waiting for ``apply()``, in a folder of its own.
    public private(set) var staged: (version: String, bundle: URL)?
    /// The check under way: one at a time.
    public private(set) var checking: Task<Void, Never>?
    /// A release was staged.
    public var onStaged: @MainActor (String) -> Void = { _ in }

    public init(own: String?, installed: URL, seams: Seams) {
        self.own = own.flatMap { Self.isRelease($0) ? $0 : nil }
        self.installed = installed
        self.seams = seams
    }

    /// The release an app built from release `own` becomes at a control plane of version `server`:
    /// the server's, when both are releases and differ; nil otherwise.
    public nonisolated static func wanted(own: String?, server: String?) -> String? {
        guard let own, let server, isRelease(own), isRelease(server), own != server else { return nil }
        return server
    }

    /// Whether `version` is a release's, three numbers and nothing else, so it is safe in a URL.
    nonisolated static func isRelease(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { (1 ... 6).contains($0.count) && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    /// Release `version`'s app, and its SHA-256.
    public nonisolated static func zip(of version: String) -> URL {
        releases.appending(path: "v\(version)").appending(path: "Sail-\(version).zip")
    }

    public nonisolated static func digest(of version: String) -> URL {
        releases.appending(path: "v\(version)").appending(path: "Sail-\(version).zip.sha256")
    }

    /// The code requirement a bundle must meet to replace this app: Apple's anchor, a Developer ID
    /// certificate of team `team`, and the app's own identifier; nil when either is not well formed
    /// (an app signed ad hoc has no team), and so no bundle can meet it.
    public nonisolated static func requirement(team: String?, identifier: String?) -> String? {
        guard let team, let identifier, team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }),
              !identifier.isEmpty, identifier.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate 1[field.1.2.840.113635.100.6.2.6]"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// Fetches and stages the release a control plane of version `server` wants, unless it is
    /// staged already or a check is under way; a server back at this app's own release drops what
    /// was staged.
    @discardableResult
    public func check(server: String?) -> Task<Void, Never>? {
        guard checking == nil else { return nil }
        let wanted = Self.wanted(own: own, server: server)
        if let staged, staged.version != wanted { drop() }
        guard let wanted, staged == nil else { return nil }
        let seams = seams, installed = installed
        checking = Task { [weak self] in
            let staging = await Task.detached { await Self.stage(wanted, beside: installed, seams) }.value
            guard let self else { return }
            checking = nil
            guard let staging else { return }
            staged = (wanted, staging)
            onStaged(wanted)
        }
        return checking
    }

    /// The staged bundle in the installed one's place, in one swap, the old one removed with its
    /// folder; false, the installed one standing, where none is staged or the swap failed.
    public func apply() -> Bool {
        guard let staged else { return false }
        self.staged = nil
        defer { try? FileManager.default.removeItem(at: staged.bundle.deletingLastPathComponent()) }
        do {
            _ = try FileManager.default.replaceItemAt(installed, withItemAt: staged.bundle, backupItemName: nil, options: .usingNewMetadataOnly)
            return true
        } catch {
            seams.log("the app's new release could not replace it: \(Self.kind(of: error))")
            return false
        }
    }

    private func drop() {
        guard let staged else { return }
        self.staged = nil
        try? FileManager.default.removeItem(at: staged.bundle.deletingLastPathComponent())
    }

    /// Release `version`'s bundle fetched, checked and unpacked into a folder on `installed`'s
    /// volume, so ``apply()`` is one swap; nil, everything it fetched removed, when any of it failed.
    nonisolated static func stage(_ version: String, beside installed: URL, _ seams: Seams) async -> URL? {
        var fetched: [URL] = [], folder: URL?, bytes = 0
        defer { fetched.forEach { try? FileManager.default.removeItem(at: $0) } }
        do {
            let zip = try await seams.fetch(zip(of: version))
            fetched.append(zip)
            bytes = (try? FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? Int) ?? 0
            let digest = try await seams.fetch(digest(of: version))
            fetched.append(digest)
            guard try sha256(of: zip) == expected(in: digest) else { throw Refusal.digest }
            let into = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
            folder = into
            try await seams.unpack(zip, into)
            let bundle = into.appending(path: bundleName)
            guard release(of: bundle) == version else { throw Refusal.notTheRelease }
            guard seams.trusted(bundle) else { throw Refusal.untrusted }
            seams.log("the app's new release is ready: \(bytes) bytes")
            return bundle
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            seams.log("the app's new release was not staged after \(bytes) bytes: \(kind(of: error))")
            return nil
        }
    }

    /// The release the bundle at `bundle` says it is a build of.
    nonisolated static func release(of bundle: URL) -> String? {
        guard let data = try? Data(contentsOf: bundle.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return info[releaseKey] as? String
    }

    /// The SHA-256 a `.sha256` file names, as lower-case hex; nil when it names none.
    nonisolated static func expected(in file: URL) throws -> String? {
        let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.count == 64 && text.allSatisfy(\.isHexDigit) ? text : nil
    }

    nonisolated static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hash.update(chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// What failed, in words that carry no path or name.
    nonisolated static func kind(of error: any Error) -> String {
        if let refusal = error as? Refusal { return "\(refusal)" }
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }
}
