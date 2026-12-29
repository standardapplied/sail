import Foundation
import SailAPI
import SailTerminal
import Synchronization

/// A delete of an artifact the person asked for: on its way, or refused in the server's words.
public enum ArtifactDelete: Equatable, Sendable {
    case deleting
    case failed(SailError)
}

/// The bytes of an artifact a screen shows, in a file of the app's own temporary folder: arriving (how many, of how many where the
/// server says), written, or failed in the server's words. The file goes when the last screen that holds it lets it go, and every
/// one when the store stops (a sign-out).
public struct ArtifactDownload: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case arriving(received: Int, whole: Int?)
        /// Written whole, its length and SHA-256 the artifact's, in a file the app named from what its bytes sniff as, and how it may be
        /// shown (``ArtifactViewer``).
        case written(URL, ArtifactViewer)
        case failed(SailError)
    }

    public let hash: String
    /// Where its bytes are written, in a folder of its own.
    public let file: URL
    public internal(set) var state: State
}

/// The SHA-256 of a download's bytes, fed as its chunks arrive from whichever thread they arrive on.
private final class Digest: Sendable {
    private let hash = Mutex(SHA256())

    func update(_ bytes: [UInt8]) {
        hash.withLock { $0.update(bytes) }
    }

    func hex() -> String {
        hash.withLock { held in
            let digest = held
            return digest.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }
}

/// Lets a download's progress through once each hundredth, from whichever thread its chunks arrive on.
private final class ProgressGate: Sendable {
    private let told = Mutex(-1)

    func passes(_ hundredths: Int) -> Bool {
        told.withLock { last in
            guard hundredths > last else { return false }
            last = hundredths
            return true
        }
    }
}

/// A thread's artifacts (WIRE.md section 4za): the deliverables its agents and people published, which a screen lists and opens. They
/// are read only where a screen asks (``list(artifactsOf:)``), a page at a time, newest change first, and held at a cursor as a
/// thread's sub-threads are: kept true by `artifact.published`, read again after a break while a screen lists them, let go after a
/// break where none does. One deleted leaves them by `artifact.deleted` (WIRE.md 4zn, R3), the person's own by their delete's answer.
///
/// An artifact's bytes are fetched for a screen that shows it (``open(bytesOf:)``), streamed to a file in a folder of the store's own
/// under the app's temporary folder, never held whole in memory; the token goes in the request's header alone. The file is removed
/// when the last screen holding it lets it go (``close(bytesOf:)``), and the whole folder when the store stops. Nothing of it is
/// logged.
extension SessionStore {
    /// The page a list of artifacts asks for.
    static let artifactPage = 50

    /// The key every artifact the person may see across the company is listed under (`GET /v1/artifacts`, WIRE.md 4za), held as a
    /// thread's are: by no thread, as no thread's id is empty.
    public static let everyArtifact = ""

    /// The page of the list under `key` the read asks: the company's (``everyArtifact``), or thread `key`'s.
    private func artifactPage(of key: String, cursor: String? = nil) -> Endpoint<ArtifactPage> {
        key == Self.everyArtifact ? .artifacts(cursor: cursor, limit: Self.artifactPage) : .artifacts(thread: key, cursor: cursor, limit: Self.artifactPage)
    }

    /// A screen lists thread `id`'s artifacts: they are read unless held at a cursor. Each call is matched by ``unlist(artifactsOf:)``.
    public func list(artifactsOf id: String) {
        artifactLists[id, default: 0] += 1
        guard failed[.artifacts(id)] == nil else { return }
        readArtifacts(of: id)
    }

    /// A screen that listed thread `id`'s artifacts went away. They stay held until a break, as a list no screen shows does.
    public func unlist(artifactsOf id: String) {
        guard let count = artifactLists[id] else { return }
        artifactLists[id] = count > 1 ? count - 1 : nil
    }

    /// Whether more of thread `id`'s artifacts are left to read.
    public func moreArtifacts(leftOf id: String) -> Bool {
        artifactsNext[id] != nil
    }

    /// Artifact `id` as the store holds it: in a thread's list, or read alone.
    public func artifact(_ id: String) -> Artifact? {
        guard !artifactsDeleted.contains(id) else { return nil }
        for list in artifacts.values { if let held = list.first(where: { $0.id == id }) { return held } }
        return artifactsRead[id]
    }

    /// Whether the server said it has no artifact `id` for the person, as its read or its bytes were refused as not found or forbidden.
    public func artifactGone(_ id: String) -> Bool {
        if artifactsGone.contains(id) { return true }
        guard case let .failed(.refused(refusal))? = downloads[id]?.state else { return false }
        return [.known(.notFound), .known(.forbidden)].contains(refusal.code)
    }

    /// Whether the person deleted artifact `id`: a screen of it goes.
    public func artifactDeleted(_ id: String) -> Bool {
        artifactsDeleted.contains(id)
    }

    /// A screen shows artifact `id` (its preview): it is kept, read alone unless a list holds it, and read alone again after every break
    /// while it is kept, whatever list holds it then; one the server no longer has for the person stays said so. Each call is matched
    /// by ``release(artifact:)``.
    public func keep(artifact id: String) {
        artifactKeeps[id, default: 0] += 1
        if let held = artifact(id), !artifactsGone.contains(id) { artifactsRead[id] = held } else { read(artifact: id) }
    }

    /// A screen of artifact `id` went away; once none shows it, it is read alone no more.
    public func release(artifact id: String) {
        guard let count = artifactKeeps[id] else { return }
        artifactKeeps[id] = count > 1 ? count - 1 : nil
    }

    /// Artifact `id` read alone, once at a time.
    func read(artifact id: String) {
        guard !artifactsDeleted.contains(id) else { return }
        let failure: @MainActor (SailError) -> Void = { [self] error in
            if case let .refused(refusal) = error, [.known(.notFound), .known(.forbidden)].contains(refusal.code) { artifactsGone.insert(id) }
            failed[.artifact(id)] = error
            onChange(.artifacts)
        }
        fetch(.artifact(id), failure: failure, { [client] () async throws(SailError) in try await client.read(.artifact(id)) }, still: { true }) { [self] answer, _ in
            guard !artifactsDeleted.contains(id) else { return }
            failed[.artifact(id)] = nil
            artifactsGone.remove(id)
            artifactsRead[id] = answer.artifact
        }
    }

    /// The first page of thread `id`'s artifacts read, unless they are held at a cursor.
    func readArtifacts(of id: String) {
        guard artifactsAt[id] == nil else { return }
        fetch(
            .artifacts(id), { [client, page = artifactPage(of: id)] () async throws(SailError) in try await client.read(page) },
            still: { [self] in artifactsAt[id] == nil && artifactLists[id] != nil }
        ) { [self] page, at in
            hold(page, artifactsOf: id, at: at)
        }
    }

    /// The next page of thread `id`'s artifacts joins those held, when there is one, which are then held at the older of their cursor
    /// and the page's, the events after that applied again.
    public func moreArtifacts(of id: String) {
        guard let cursor = artifactsNext[id], artifactsAt[id] != nil else { return }
        fetch(
            .artifacts(id), page: cursor,
            { [client, page = artifactPage(of: id, cursor: cursor)] () async throws(SailError) in try await client.read(page) },
            still: { [self] in artifactsAt[id] != nil && artifactsNext[id] == cursor }
        ) { [self] page, at in
            let held = artifacts[id] ?? []
            artifactsGone.subtract(page.artifacts.map(\.id))
            let read = page.artifacts.filter { row in !artifactsDeleted.contains(row.id) && !held.contains { $0.id == row.id } }
            artifacts[id] = (held + read).sorted(by: Self.newestChanged)
            artifactsNext[id] = page.next
            artifactsAt[id] = min(artifactsAt[id] ?? at, at)
        }
    }

    /// Pull to refresh on the artifacts of thread `id` (or every artifact, ``everyArtifact``): their first page read from the
    /// server whatever is held, in place of them once it lands. It returns once the read has landed or failed, the store moved on,
    /// or the pull was cancelled; a list no screen shows any more is read into nothing. A failure is said only of a list not held.
    public func refreshArtifacts(of id: String) async {
        await refresh(
            { [client, page = artifactPage(of: id)] () async throws(SailError) in try await client.read(page) }, still: { [self] in artifactLists[id] != nil },
            failed: { [self] error in
                guard artifactLists[id] != nil, artifactsAt[id] == nil else { return }
                failed[.artifacts(id)] = error
                onChange(.artifacts)
            }
        ) { [self] page, at in
            hold(page, artifactsOf: id, at: at)
        }
    }

    /// A read's first page in place of what was held of thread `id`'s artifacts, those the person deleted left out.
    func hold(_ page: ArtifactPage, artifactsOf id: String, at: Cursor) {
        failed[.artifacts(id)] = nil
        artifactsGone.subtract(page.artifacts.map(\.id))
        artifacts[id] = page.artifacts.filter { !artifactsDeleted.contains($0.id) }.sorted(by: Self.newestChanged)
        artifactsNext[id] = page.next
        artifactsAt[id] = at
    }

    /// An artifact published: it joins its thread's artifacts and every artifact, where each is held and the event is news to it.
    func apply(artifact change: Change) throws(SailError) -> Changed {
        let published = try change.object(Artifact.self)
        guard !artifactsDeleted.contains(published.id) else { return [] }
        let keys = [published.threadID ?? change.threadID, Self.everyArtifact].compactMap(\.self)
        var changed: Changed = []
        for id in keys {
            guard let held = artifacts[id], fresh(&artifactsAt[id], change.id) else { continue }
            artifacts[id] = ([published] + held.filter { $0.id != published.id }).sorted(by: Self.newestChanged)
            changed = .artifacts
        }
        return changed
    }

    /// An artifact deleted, by anyone: it leaves every list held, and a screen that shows it says it is gone. A deletion is for good,
    /// so no cursor holds it back.
    func apply(artifactDeleted change: Change) throws(SailError) -> Changed {
        let gone = try change.object(ArtifactDeleted.self).id
        let held = artifacts.values.contains { list in list.contains { $0.id == gone } }
        guard held || artifactsRead[gone] != nil || artifactKeeps[gone] != nil else { return [] }
        artifacts = artifacts.mapValues { $0.filter { $0.id != gone } }
        artifactsRead[gone] = nil
        artifactsGone.insert(gone)
        return .artifacts
    }

    /// After a break: the lists no screen shows are let go, and the artifacts read alone that no screen keeps; the rest stay as they
    /// were, at no cursor, until their read answers, and each artifact a screen keeps is read alone again.
    func readArtifactsAgain() {
        for id in artifacts.keys where artifactLists[id] == nil { (artifacts[id], artifactsNext[id]) = (nil, nil) }
        artifactsAt = [:]
        artifactsRead = artifactsRead.filter { artifactKeeps[$0.key] != nil }
        for id in artifactLists.keys.sorted() { readArtifacts(of: id) }
        for id in artifactKeeps.keys.sorted() { read(artifact: id) }
    }

    /// Deletes artifact `id`, once at a time: its owner may, and an admin where it is not a person's own. Done, it leaves every list
    /// held and the bytes a screen holds of it; refused, the refusal stays for the screen to say until ``letGoDelete(of:)``.
    public func delete(artifact id: String) {
        guard asks, artifactDeletes[id] != .deleting else { return }
        artifactDeletes[id] = .deleting
        onChange(.artifacts)
        spawn { [self] in
            do throws(SailError) {
                _ = try await client.send(.deleteArtifact(id))
                artifactDeletes[id] = nil
                artifactsDeleted.insert(id)
                artifacts = artifacts.mapValues { $0.filter { $0.id != id } }
                artifactsRead[id] = nil
            } catch {
                guard !ends(error) else { return }
                artifactDeletes[id] = .failed(error)
            }
            onChange(.artifacts)
        }
    }

    /// The refusal of a delete of artifact `id` has been said.
    public func letGoDelete(of id: String) {
        guard case .failed? = artifactDeletes[id] else { return }
        artifactDeletes[id] = nil
        onChange(.artifacts)
    }

    /// The most bytes fetched as a screen opens: a larger artifact waits for the person's Download, so a phone on a metered network does
    /// not fetch 50 MB unasked. The size an artifact says is the publisher's word: the download stops at the limit whatever it says.
    public nonisolated static let artifactFetchLimit = 20_000_000

    /// A screen shows artifact `artifact`'s bytes: fetched to a file unless one is held or on its way (a hold counted either way);
    /// fetched again after a failure. Up to ``artifactFetchLimit`` bytes, or the server's ceiling where the person `asked` (pressed
    /// Download). Each call is matched by ``close(bytesOf:)``.
    public func open(bytesOf artifact: Artifact, asked: Bool = false) {
        downloadHolders[artifact.id, default: 0] += 1
        if let held = downloads[artifact.id], held.hash == artifact.contentHash {
            guard case .failed = held.state else { return }
        }
        download(artifact, asked: asked)
    }

    /// Asks again for the bytes whose fetch failed, for the screens that hold them.
    public func fetchAgain(bytesOf artifact: Artifact, asked: Bool = false) {
        guard downloadHolders[artifact.id] != nil, case .failed? = downloads[artifact.id]?.state else { return }
        download(artifact, asked: asked)
    }

    /// A screen no longer shows artifact `id`'s bytes: once none does, their fetch ends and their file is removed.
    public func close(bytesOf id: String) {
        guard let count = downloadHolders[id] else { return }
        guard count <= 1 else { return downloadHolders[id] = count - 1 }
        downloadHolders[id] = nil
        downloadTasks.removeValue(forKey: id)?.cancel()
        if let held = downloads.removeValue(forKey: id) { try? FileManager.default.removeItem(at: held.file.deletingLastPathComponent()) }
        onChange(.downloads)
    }

    /// Every fetch ended and every file removed with the store's folder: the store stops.
    func letGoDownloads() {
        for task in downloadTasks.values { task.cancel() }
        (downloadTasks, downloads, downloadHolders) = ([:], [:], [:])
        try? FileManager.default.removeItem(at: artifactFolder)
    }

    /// The folder every store's artifact bytes are written under, each store's in one of its own, under the app's own temporary
    /// folder (which the system may empty too). An app removes it whole at launch, before any store, for what a store ended by the
    /// system left (``sweepArtifactFiles()``).
    public static let artifactRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SailArtifacts", isDirectory: true)

    /// Removes every artifact file a store of an earlier launch left: called once, at launch, before any store fetches.
    public static func sweepArtifactFiles() {
        try? FileManager.default.removeItem(at: artifactRoot)
    }

    private func download(_ artifact: Artifact, asked: Bool) {
        guard asks else { return }
        let id = artifact.id, whole = artifact.sizeBytes
        downloadTasks.removeValue(forKey: id)?.cancel()
        if let held = downloads[id] { try? FileManager.default.removeItem(at: held.file.deletingLastPathComponent()) }
        let folder = artifactFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = folder.appendingPathComponent("bytes")
        downloads[id] = ArtifactDownload(hash: artifact.contentHash, file: file, state: .arriving(received: 0, whole: whole))
        onChange(.downloads)
        let gate = ProgressGate(), digest = Digest()
        let progress: @Sendable (Int, Int?) -> Void = { [weak self] received, told in
            let total = told ?? whole
            guard gate.passes(total > 0 ? min(received * 100 / total, 100) : 100) else { return }
            Task { @MainActor [weak self] in self?.arrived(received, of: total, into: file, for: id) }
        }
        let limit = asked ? SailClient.artifactCeiling : Self.artifactFetchLimit
        downloadTasks[id] = Task { [weak self, client] in
            let outcome: Result<(URL, ArtifactViewer), SailError>
            do throws(SailError) {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let written = try await client.download(
                    artifact: id, to: file, limit: limit, expected: whole, chunk: { digest.update($0) }, progress: progress
                )
                outcome = .success(try Self.settle(file, of: artifact, written: written, digest: digest.hex()))
            } catch {
                outcome = .failure(error)
            }
            self?.finished(id, outcome, file: file)
        }
    }

    /// The bytes written at `file` taken as `artifact`'s only when their length is its size and their SHA-256 its hash (lowercase hex,
    /// nothing else); then, from that one snapshot of the artifact and one sniff of the bytes, how they may be shown and the name the
    /// app gives them beside where they were written (``ArtifactViewer/decide(filename:mime:head:size:)``), together, so the viewer
    /// and the name cannot come from two readings. Anything else is refused.
    nonisolated static func settle(_ file: URL, of artifact: Artifact, written: Int, digest: String) throws(SailError) -> (URL, ArtifactViewer) {
        let route = "GET /v1/artifacts/\(artifact.id)/content"
        guard written == artifact.sizeBytes else {
            throw .undecodable(Undecodable(route: route, field: "(body)", reason: "it is \(written) bytes, not the \(artifact.sizeBytes) the artifact says"))
        }
        guard !digest.isEmpty, digest == artifact.contentHash.lowercased() else {
            throw .undecodable(Undecodable(route: route, field: "(body)", reason: "its bytes are not the artifact's (the hash differs)"))
        }
        let decision = ArtifactViewer.decide(filename: artifact.filename, mime: artifact.mimeType, head: head(of: file), size: written)
        let named = file.deletingLastPathComponent().appendingPathComponent(name(of: artifact, extension: decision.fileExtension))
        do {
            try FileManager.default.moveItem(at: file, to: named)
        } catch {
            throw .unsendable("The downloaded file cannot be named.")
        }
        return (named, decision.viewer)
    }

    /// The first bytes of `file`, which say what it is.
    nonisolated static func head(of file: URL) -> [UInt8] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        return [UInt8]((try? handle.read(upToCount: ArtifactViewer.sniffed)) ?? Data())
    }

    /// The name the app gives an artifact's file: its own name's stem, made safe, and the extension its bytes decided; its own name made
    /// safe where they decided none (Share only).
    nonisolated static func name(of artifact: Artifact, extension decided: String?) -> String {
        let filename = safeName(artifact.filename)
        guard let ext = decided else { return filename }
        let stem = filename.contains(".") ? String(filename[..<(filename.lastIndex(of: ".") ?? filename.endIndex)]) : filename
        return bounded(stem.isEmpty ? "artifact" : stem, bytes: 255 - ext.utf8.count - 1) + "." + ext
    }

    private func arrived(_ received: Int, of whole: Int, into file: URL, for id: String) {
        guard let held = downloads[id], held.file == file, case let .arriving(before, _) = held.state, received > before else { return }
        downloads[id]?.state = .arriving(received: received, whole: whole)
        onChange(.downloads)
    }

    private func finished(_ id: String, _ outcome: Result<(URL, ArtifactViewer), SailError>, file: URL) {
        guard !Task.isCancelled, downloads[id]?.file == file else {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            return
        }
        downloadTasks[id] = nil
        switch outcome {
        case let .success((named, viewer)): downloads[id]?.state = .written(named, viewer)
        case let .failure(error):
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            if ends(error) { return }
            if case let .refused(refusal) = error, [.known(.notFound), .known(.forbidden)].contains(refusal.code) { artifactsGone.insert(id) }
            downloads[id]?.state = .failed(error)
        }
        onChange(.downloads)
    }

    /// A file's name as the folder holds it: the server's own, its path separators and leading dots taken out, never empty.
    nonisolated static func safeName(_ filename: String) -> String {
        let plain = ArtifactWords.clean(filename)
        let kept = String(plain.map { "/\\:".contains($0) ? "_" : $0 }).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return kept.isEmpty ? "artifact" : bounded(kept, bytes: 255)
    }

    /// `text` cut to at most `bytes` bytes of UTF-8, on a character's edge.
    nonisolated static func bounded(_ text: String, bytes: Int) -> String {
        var kept = ""
        for character in text {
            guard kept.utf8.count + character.utf8.count <= bytes else { break }
            kept.append(character)
        }
        return kept
    }

    /// Artifacts in the server's order: the newest change first, and of two changed together the greater id.
    static func newestChanged(_ first: Artifact, _ second: Artifact) -> Bool {
        (first.updatedAt, first.id) > (second.updatedAt, second.id)
    }
}
