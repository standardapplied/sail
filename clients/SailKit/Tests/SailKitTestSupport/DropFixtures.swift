import Foundation
import SailAPI
import SailTerminal
import Synchronization

/// Tickets from `door`, or refusals as the API words them.
public final class RunnerTickets: TicketSource {
    public let door: FakeRunnerDoor
    private let refusing = Mutex<Refusal?>(nil)
    private let asked = Mutex<[TicketRequest]>([])

    public init(_ door: FakeRunnerDoor) {
        self.door = door
    }

    public func refuse(_ refusal: Refusal?) {
        refusing.withLock { $0 = refusal }
    }

    public var requests: [TicketRequest] {
        asked.withLock { $0 }
    }

    public func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
        asked.withLock { $0.append(request) }
        if let refusal = refusing.withLock({ $0 }) { throw .refused(refusal) }
        return door.issue(for: request)
    }
}

/// A folder of a test's own to drop from, removed when the test ends.
public final class DropDisk {
    public let root: URL

    public init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    public func file(_ path: String, _ bytes: [UInt8], executable: Bool = false) throws -> String {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: url)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        return url.path
    }

    public func path(_ path: String) -> String {
        root.appendingPathComponent(path).path
    }
}
