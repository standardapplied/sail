import Foundation
@testable import SailFiles
import SailTerminal
import Synchronization
import Testing

/// An app built from a release follows its control plane's release: which version it wants, where
/// it fetches it, the signature it demands, what it refuses to stage, and the one swap that puts a
/// staged bundle in the installed one's place, all on a disk of the test's own.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct AppUpdateTests {
    /// A release on a disk of the test's: its zip's bytes, the digest published beside them, the
    /// bundle the zip unpacks to, and every URL asked, in order.
    final class Release: Sendable {
        let root: URL
        let asked = Mutex<[URL]>([]), logged = Mutex<[String]>([])
        let missing: Bool, unpacks: Bool, trusted: Bool
        /// What only this release's bundle holds, so a folder is told as this release's by its content: a name
        /// Foundation frees on Linux is handed to the next stage, whose test is not this one.
        let token = UUID().uuidString

        init(version: String, says: String? = nil, digest: String? = nil, missing: Bool = false, unpacks: Bool = true, trusted: Bool = true) throws {
            root = FileManager.default.temporaryDirectory.appending(path: "app-update-\(UUID().uuidString)")
            self.missing = missing
            self.unpacks = unpacks
            self.trusted = trusted
            let zip = Data("the zip of \(version)".utf8)
            try FileManager.default.createDirectory(at: root.appending(path: "Sail.app/Contents"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: root.appending(path: "fetched"), withIntermediateDirectories: true)
            try zip.write(to: root.appending(path: "zip"))
            try Data((digest ?? Self.hex(zip)).utf8 + [10]).write(to: root.appending(path: "sha256"))
            try AppUpdateTests.info(says ?? version).write(to: root.appending(path: "Sail.app/Contents/Info.plist"))
            try Data("new".utf8).write(to: root.appending(path: "Sail.app/Contents/which"))
            try Data(token.utf8).write(to: root.appending(path: "Sail.app/Contents/token"))
        }

        func holds(_ folder: URL) -> Bool {
            (try? String(contentsOf: folder.appending(path: "Sail.app/Contents/token"), encoding: .utf8)) == token
        }

        static func hex(_ data: Data) -> String {
            var hash = SHA256()
            hash.update(data)
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }

        var seams: AppUpdate.Seams {
            AppUpdate.Seams(fetch: { [self] url in
                asked.withLock { $0.append(url) }
                if missing { throw URLError(.fileDoesNotExist) }
                let copy = root.appending(path: "fetched/\(UUID().uuidString)")
                try FileManager.default.copyItem(at: root.appending(path: url.pathExtension == "sha256" ? "sha256" : "zip"), to: copy)
                return copy
            }, unpack: { [self] _, folder in
                if !unpacks { throw CocoaError(.fileReadCorruptFile) }
                try FileManager.default.copyItem(at: root.appending(path: "Sail.app"), to: folder.appending(path: "Sail.app"))
            }, trusted: { [self] _ in trusted }, log: { [self] line in logged.withLock { $0.append(line) } })
        }

        var fetched: [String] {
            asked.withLock { $0.map(\.absoluteString) }
        }

        var said: [String] {
            logged.withLock { $0 }
        }
    }

    static let fetching = "the control plane runs 0.81.0 and this app 0.80.0: fetching it"

    nonisolated static func info(_ release: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": release, "SailRelease": release], format: .xml, options: 0)
    }

    /// An installed bundle of release `own` in an Applications folder of the test's.
    static func installed(_ own: String = "0.80.0") throws -> URL {
        let app = FileManager.default.temporaryDirectory.appending(path: "applications-\(UUID().uuidString)/Sail.app")
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        try info(own).write(to: app.appending(path: "Contents/Info.plist"))
        try Data("old".utf8).write(to: app.appending(path: "Contents/which"))
        return app
    }

    static func which(_ bundle: URL) -> String? {
        (try? Data(contentsOf: bundle.appending(path: "Contents/which"))).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func aReleaseFollowsItsServersReleaseUpOrDownAndNothingElse() {
        #expect(AppUpdate.wanted(own: "0.80.0", server: "0.81.0") == "0.81.0")
        #expect(AppUpdate.wanted(own: "0.81.0", server: "0.80.0") == "0.80.0", "an app follows its server down too")
        #expect(AppUpdate.wanted(own: "0.80.0", server: "0.80.0") == nil)
        #expect(AppUpdate.wanted(own: nil, server: "0.81.0") == nil, "a build that is no release never updates itself")
        #expect(AppUpdate.wanted(own: "", server: "0.81.0") == nil)
        #expect(AppUpdate.wanted(own: "0.80.0", server: nil) == nil, "a server that says no version is not followed")
        for server in ["dev", "0.81.0-SNAPSHOT", "0.81", "0.81.0.1", "../0.81.0", "0.81.0/../x", "0.8a.0", "0..0", "0.81.٣", "1234567.0.0"] {
            #expect(AppUpdate.wanted(own: "0.80.0", server: server) == nil, "\(server) is no release")
        }
        #expect(AppUpdate.wanted(own: "dev", server: "0.81.0") == nil)
    }

    @Test func aReleasesAppAndItsDigestAreFetchedFromItsGitHubReleaseOverHTTPS() {
        #expect(AppUpdate.zip(of: "0.81.0").absoluteString == "https://github.com/standardapplied/sail/releases/download/v0.81.0/Sail-0.81.0.zip")
        #expect(AppUpdate.digest(of: "0.81.0").absoluteString == "https://github.com/standardapplied/sail/releases/download/v0.81.0/Sail-0.81.0.zip.sha256")
    }

    @Test func onlyADeveloperIDSignatureOfTheRunningAppsTeamAndIdentifierIsTaken() {
        #expect(AppUpdate.requirement(team: "AB12CD34EF", identifier: "sh.standardapplied.sail") == """
        anchor apple generic and identifier "sh.standardapplied.sail" and certificate 1[field.1.2.840.113635.100.6.2.6] \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "AB12CD34EF"
        """)
        #expect(AppUpdate.requirement(team: nil, identifier: "sh.standardapplied.sail") == nil, "an app signed ad hoc has no team, and takes nothing")
        for team in ["", "ab12cd34ef", "AB12CD34E", "AB12CD34EFG", "AB12CD34\"F", "AB12CD 4EF"] {
            #expect(AppUpdate.requirement(team: team, identifier: "sh.standardapplied.sail") == nil, "team \(team)")
        }
        for identifier in [nil, "", "sh.standardapplied.sail\" or anchor apple", "sh standardapplied"] {
            #expect(AppUpdate.requirement(team: "AB12CD34EF", identifier: identifier) == nil, "identifier \(identifier ?? "none")")
        }
    }

    @Test func aServerAtAnotherReleaseStagesThatReleasesCheckedAppOnceAndRemovesWhatItFetched() async throws {
        let release = try Release(version: "0.81.0"), installed = try Self.installed()
        let update = AppUpdate(own: "0.80.0", installed: installed, seams: release.seams)
        var told: [String] = []
        update.onStaged = { told.append($0) }
        #expect(await update.check(server: "0.81.0").value == .ready("0.81.0"))
        let staged = try #require(update.staged, "nothing staged: \(release.said)")
        #expect(staged.version == "0.81.0" && told == ["0.81.0"] && Self.which(staged.bundle) == "new")
        #expect(release.fetched == [AppUpdate.zip(of: "0.81.0"), AppUpdate.digest(of: "0.81.0")].map(\.absoluteString))
        let left = try FileManager.default.contentsOfDirectory(atPath: release.root.appending(path: "fetched").path)
        #expect(left.isEmpty, "the fetched files stayed: \(left.count)")
        #expect(await update.check(server: "0.81.0").value == .ready("0.81.0") && release.fetched.count == 2, "a release staged is fetched again")
        #expect(told == ["0.81.0"] && release.said == [Self.fetching, "the app's new release is ready: 17 bytes"])
    }

    @Test func versionsThatMatchOrAnAppThatIsNoReleaseFetchNothingAndSaySo() async throws {
        let release = try Release(version: "0.81.0"), installed = try Self.installed()
        #expect(await AppUpdate(own: "0.81.0", installed: installed, seams: release.seams).check(server: "0.81.0").value == .current("0.81.0"))
        for own in [nil, "dev"] {
            let said = await AppUpdate(own: own, installed: installed, seams: release.seams).check(server: "0.81.0").value
            #expect(said == .failed("This build of Sail is not a release, so it does not update itself."), "\(own ?? "no release"): \(said)")
        }
        #expect(release.fetched.isEmpty && release.said.isEmpty)
    }

    /// A control plane that says no release (one older than whoami's version, or a build of its
    /// own) is followed nowhere: the check says so in words and in the log, fetches nothing, and
    /// drops a release staged for another.
    @Test(arguments: [nil, "dev"]) func aControlPlaneThatNamesNoReleaseChecksNothingAndSaysSo(_ server: String?) async throws {
        let release = try Release(version: "0.81.0"), installed = try Self.installed()
        let update = AppUpdate(own: "0.80.0", installed: installed, seams: release.seams)
        await update.check(server: "0.81.0").value
        #expect(update.staged != nil)
        #expect(await update.check(server: server).value == .failed("Your control plane does not say which release of Sail it runs."))
        #expect(update.staged == nil && release.fetched.count == 2 && release.said.last == "the control plane names no release: nothing checked")
    }

    @Test(arguments: [
        ("a digest of other bytes", AppUpdateTests.Fault.digest, "digest", "The download of Sail 0.81.0 is not the file its release published."),
        ("no digest at all", .notADigest, "digest", "The download of Sail 0.81.0 is not the file its release published."),
        ("a zip that does not unpack", .unpack, "\(CocoaError.errorDomain) \(CocoaError.fileReadCorruptFile.rawValue)", "The download of Sail 0.81.0 could not be unpacked."),
        ("a bundle of another release", .otherRelease, "notTheRelease", "The download of Sail 0.81.0 is another release."),
        ("a signature that is not the app's", .untrusted, "untrusted", "The download of Sail 0.81.0 is not signed as this Sail is."),
    ])
    func aReleaseThatFailsAnyCheckIsNotStagedLeavesNothingAndSaysWhy(_ what: String, _ fault: Fault, _ logged: String, _ words: String) async throws {
        let release = try fault.release(), installed = try Self.installed()
        let update = AppUpdate(own: "0.80.0", installed: installed, seams: release.seams)
        #expect(await update.check(server: "0.81.0").value == .failed(words), "\(what)")
        #expect(update.staged == nil, "\(what) was staged")
        #expect(release.said == [Self.fetching, "the app's new release was not staged after 17 bytes: \(logged)"], "\(what)")
        #expect(Self.which(installed) == "old")
        await update.check(server: "0.81.0").value
        #expect(release.fetched.count == 4, "\(what) is not tried again at the next check")
    }

    enum Fault: Sendable {
        case digest, notADigest, unpack, otherRelease, untrusted

        func release() throws -> Release {
            switch self {
            case .digest: try Release(version: "0.81.0", digest: String(repeating: "0", count: 64))
            case .notADigest: try Release(version: "0.81.0", digest: "<html>sign in</html>")
            case .unpack: try Release(version: "0.81.0", unpacks: false)
            case .otherRelease: try Release(version: "0.81.0", says: "0.79.0")
            case .untrusted: try Release(version: "0.81.0", trusted: false)
            }
        }
    }

    @Test func aReleaseNotPublishedYetSaysSoAndIsTriedAgainAtTheNextCheck() async throws {
        let release = try Release(version: "0.81.0", missing: true), installed = try Self.installed()
        let update = AppUpdate(own: "0.80.0", installed: installed, seams: release.seams)
        #expect(await update.check(server: "0.81.0").value == .failed("Sail 0.81.0 could not be downloaded from GitHub."))
        #expect(update.staged == nil && release.said == [Self.fetching, "the app's new release was not staged after 0 bytes: \(URLError.errorDomain) \(URLError.fileDoesNotExist.rawValue)"])
        await update.check(server: "0.81.0").value
        #expect(release.fetched.count == 2)
    }

    /// A check asked while one is under way, for any version, is answered by that one: one fetch.
    @Test func aCheckWhileOneIsUnderWayIsAnsweredByIt() async throws {
        let release = try Release(version: "0.81.0"), installed = try Self.installed()
        let update = AppUpdate(own: "0.80.0", installed: installed, seams: release.seams)
        let first = update.check(server: "0.81.0")
        #expect(update.check(server: "0.81.0") == first && update.check(server: "0.82.0") == first && update.checking == first)
        #expect(await first.value == .ready("0.81.0"))
        #expect(update.staged?.version == "0.81.0" && release.fetched.count == 2 && update.checking == nil)
    }

    @Test func aServerBackAtTheAppsOwnReleaseDropsWhatWasStaged() async throws {
        let release = try Release(version: "0.81.0"), installed = try Self.installed()
        let update = AppUpdate(own: "0.80.0", installed: installed, seams: release.seams)
        await update.check(server: "0.81.0").value
        let folder = try #require(update.staged).bundle.deletingLastPathComponent()
        #expect(await update.check(server: "0.80.0").value == .current("0.80.0") && update.staged == nil)
        #expect(!release.holds(folder), "the dropped release stayed on disk")
        #expect(!update.apply() && Self.which(installed) == "old")
    }

    @Test func applySwapsTheStagedBundleIntoTheInstalledOnesPlaceAndRemovesTheOld() async throws {
        let release = try Release(version: "0.81.0"), installed = try Self.installed()
        let update = AppUpdate(own: "0.80.0", installed: installed, seams: release.seams)
        #expect(!update.apply(), "nothing staged, and yet applied")
        await update.check(server: "0.81.0").value
        let folder = try #require(update.staged).bundle.deletingLastPathComponent()
        #expect(update.apply())
        #expect(Self.which(installed) == "new" && AppUpdate.release(of: installed) == "0.81.0")
        let beside = try FileManager.default.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path)
        #expect(beside == ["Sail.app"], "the old bundle or the swap left \(beside.count) items beside the app")
        #expect(!release.holds(folder) && update.staged == nil)
        #expect(!update.apply())
    }
}
