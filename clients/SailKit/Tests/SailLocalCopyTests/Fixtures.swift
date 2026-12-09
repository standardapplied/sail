#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy

extension MessagePage {
    /// A page that says the person has read nothing: what a test of the pages wants, the mark being another's.
    init(messages: [ChannelMessage]) {
        self.init(messages: messages, lastReadSeq: 0)
    }
}

let ada = "fde_00000000000000000000000000000001"
let bob = "fde_00000000000000000000000000000002"
let epoch = Date(timeIntervalSince1970: 1_800_000_000)

func at(_ seconds: Int) -> Date {
    epoch.addingTimeInterval(TimeInterval(seconds))
}

func me(server: String = "server-1", person: String = ada, channels: [String] = ["c1"]) -> Me {
    Me(
        person: .init(id: person, name: person == ada ? "Ada" : "Bob"), server: .init(id: server),
        channels: channels.map { Channel(id: $0, name: $0, agentsPaused: false, unread: false) }, inboxOpen: 0
    )
}

func thread(_ id: String, in channel: String = "c1", last: Int = 1, lastAt: Int = 0, read: Int = 0, title: String? = nil, activity: Int? = nil, by author: String = ada) -> ChannelThread {
    ChannelThread(
        id: id, channelID: channel, title: title ?? "Thread \(id)", visibility: .known(.channel), owner: ada, participants: [ada, bob],
        last: .init(seq: last, author: author, text: "line \(last)", at: at(lastAt)), activity: activity, lastReadSeq: read,
        computer: .init(kind: .known(.none), state: .known(.none)), createdAt: at(0)
    )
}

func message(
    _ seq: Int, in thread: String = "t1", by author: String = ada, clientID: String? = nil, text: String? = nil
) -> ChannelMessage {
    ChannelMessage(
        id: "\(thread).\(seq)", clientID: clientID.map { ClientID(rawValue: $0) }, threadID: thread, seq: seq, author: author, at: at(seq),
        kind: .known(.text), text: text ?? "message \(seq)"
    )
}

/// The page the server answers for `seqs` of a thread: newest first.
func page(_ seqs: ClosedRange<Int>, in thread: String = "t1") -> MessagePage {
    MessagePage(messages: seqs.reversed().map { message($0, in: thread) })
}

func channelPage(_ threads: [ChannelThread], next: String? = nil) -> ThreadPage {
    ThreadPage(threads: threads, next: next)
}

/// A folder of its own under the system's temporary one, removed when the test lets it go.
final class TempFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "local-copy-\(UUID().uuidString)")

    init() {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    var file: URL {
        url.appending(path: "copy.sqlite3")
    }
}

/// A copy on a file of its own, opened again as an app launch would. A blocked one starts in memory,
/// its folder being a file, until `release` puts the folder back.
@MainActor
final class Disk {
    let folder = TempFolder()
    var copy: LocalCopy
    private(set) var told: [LocalCopy.Change] = []
    let ceiling: Ceiling
    let file: URL
    private let plane: URL
    var tombstoneLimit = 1000 {
        didSet { copy.tombstoneLimit = tombstoneLimit }
    }

    init(ceiling: Ceiling = Ceiling(bytes: 100_000_000), busyMilliseconds: Int32 = 3000, blocked: Bool = false) {
        self.ceiling = ceiling
        plane = folder.url.appending(path: "plane")
        file = blocked ? plane.appending(path: "copy.sqlite3") : folder.file
        if blocked { try? Data("a file where the folder goes".utf8).write(to: plane) }
        copy = LocalCopy.open(at: file, ceiling: ceiling, person: ada, busyMilliseconds: busyMilliseconds)
        listen()
    }

    func release() {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: plane.path, isDirectory: &isFolder), !isFolder.boolValue else { return }
        try? FileManager.default.removeItem(at: plane)
    }

    func reopen() {
        copy.database.close()
        copy = LocalCopy.open(at: file, ceiling: ceiling, person: ada)
        copy.tombstoneLimit = tombstoneLimit
        listen()
    }

    private func listen() {
        copy.onChange = { [unowned self] change in told.append(change) }
    }

    func forget() {
        told = []
    }
}
#endif
