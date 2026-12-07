import Foundation
import os
import SailFiles
import Security

private let updateLog = Logger(subsystem: "sh.standardapplied.sail", category: "update")

/// The Mac's side of ``AppUpdate``: the release the bundle says it is, the running app's own team
/// read from its signature (never a constant), downloads over HTTPS, `ditto` as Finder unpacks, the
/// Security framework's check of a bundle's signature, and the app opened again once it has quit.
extension AppUpdate {
    /// The updates of the app running from `bundle`: nil for any build that is not a release signed
    /// with a team, as a CI build, a person's own build and an ad hoc signature are, which never
    /// update themselves.
    static func of(_ bundle: Bundle) -> AppUpdate? {
        guard let own = bundle.object(forInfoDictionaryKey: releaseKey) as? String, !own.isEmpty else {
            updateLog.notice("this build is no release: it never updates itself")
            return nil
        }
        guard let requirement = requirement(team: runningTeam(), identifier: bundle.bundleIdentifier) else {
            updateLog.error("release \(own, privacy: .public) is signed with no team: it never updates itself")
            return nil
        }
        return AppUpdate(own: own, installed: bundle.bundleURL, seams: .mac(requirement))
    }

    /// The team of the running app's own signature; nil when it has none.
    static func runningTeam() -> String? {
        var running: SecCode?, onDisk: SecStaticCode?, information: CFDictionary?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &onDisk) == errSecSuccess, let onDisk,
              SecCodeCopySigningInformation(onDisk, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess
        else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Opens the app at `bundle` once this process has ended: a shell, given the pid and the path
    /// as arguments, waits for the pid to go and then opens the bundle.
    static func relaunch(_ bundle: URL) {
        let waiter = Process()
        waiter.executableURL = URL(filePath: "/bin/sh")
        waiter.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$2\"", "sail-relaunch", "\(getpid())", bundle.path]
        do {
            try waiter.run()
        } catch {
            updateLog.error("the app could not be opened again")
        }
    }
}

extension AppUpdate.Seams {
    static func mac(_ requirement: String) -> Self {
        Self(fetch: fetch, unpack: unpack, trusted: { signed($0, meets: requirement) }, log: { updateLog.notice("\($0, privacy: .public)") })
    }

    private static let session = URLSession(configuration: .ephemeral)

    static func fetch(_ url: URL) async throws -> URL {
        let (file, response) = try await session.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw URLError(.badServerResponse)
        }
        let kept = FileManager.default.temporaryDirectory.appending(path: "sail-update-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: file, to: kept)
        return kept
    }

    static func unpack(_ zip: URL, into folder: URL) async throws {
        let ditto = Process()
        ditto.executableURL = URL(filePath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, folder.path]
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            ditto.terminationHandler = { $0.terminationStatus == 0 ? done.resume() : done.resume(throwing: CocoaError(.fileReadCorruptFile)) }
            do {
                try ditto.run()
            } catch {
                done.resume(throwing: error)
            }
        }
    }

    /// Whether the bundle at `bundle` is whole, every architecture and nested code included, and
    /// signed as `requirement` asks.
    static func signed(_ bundle: URL, meets requirement: String) -> Bool {
        var code: SecStaticCode?, rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule
        else { return false }
        let checks = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidityWithErrors(code, checks, rule, nil) == errSecSuccess
    }
}
