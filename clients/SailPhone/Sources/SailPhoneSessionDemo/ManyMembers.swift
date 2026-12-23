import Foundation
import SailAPI

/// The demo's server answering every channel's members with a channel of 128: the person, Ada, two agents and 124 more people, for a
/// frame of a pile whose count passes two digits (`-members-many`).
public struct ManyMembers: DemoScript {
    public static let count = 128

    public init() {}

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let parts = request.path.split(separator: "?").first?.split(separator: "/").map(String.init) ?? []
        guard request.method == .get, parts.count == 4, parts[1] == "channels", parts[3] == "members" else { return nil }
        let list = MemberList(members: Self.members(of: parts[2]))
        guard let body = try? JSONEncoder().encode(list) else { return nil }
        return HTTPResponse(status: 200, headers: ["content-type": "application/json", "seq": "1"], body: body)
    }

    static func members(of channel: String) -> [Member] {
        let known = [
            Member(channelID: channel, kind: .known(.person), id: DemoThreads.me, name: "Uday", handle: "uday", left: false),
            Member(channelID: channel, kind: .known(.person), id: DemoThreads.bob, name: "Ada Lovelace", handle: "ada", left: false),
            Member(channelID: channel, kind: .known(.agent), id: "claude-code", name: "Claude Code", handle: "claude-code", left: false, harness: .known(.claudeCode)),
            Member(channelID: channel, kind: .known(.agent), id: "codex", name: "Codex", handle: "codex", left: false, harness: .known(.codex)),
        ]
        let more = (0 ..< count - known.count).map { index in
            Member(channelID: channel, kind: .known(.person), id: String(format: "fde_%032d", 100 + index), name: "Person \(index + 1)", handle: "p\(index + 1)", left: false)
        }
        return known + more
    }
}
