import SailAPI
import SailDesign
import SailPhoneSession
import SailTouchLook
import SwiftUI

/// What the composition hangs on a channel's page that another part of the app draws. Each is nil until the one who composes the app
/// wires it, and draws nothing until then.
public enum ChannelView {
    /// The channel's Knowledge, by the channel's id: its menu card's Knowledge row opens it over the channel's page. With none, the
    /// card draws no such row.
    @MainActor public static var knowledge: (@MainActor (_ session: PhoneSession, _ channel: String) -> AnyView)?
}

/// The channel's menu card, a pure function of what the channel holds (owner, 26 Dec, after Slack's): its name, and under it how many
/// people and agents are in it (only the counts it has); Add and Search; its views, the one shown filled (Threads, Board, and Knowledge
/// once it is wired); then its People and agents, counted, and its Environment, each a page of its own.
struct ChannelMenuFacts: Equatable {
    /// The ids the card's actions and rows go by.
    enum ID {
        static let add = "add", search = "search", threads = "threads", board = "board", knowledge = "knowledge", people = "people", environment = "environment"
    }

    /// The view of the channel shown now.
    enum Shown: Equatable {
        case threads, board
    }

    let title: String
    let detail: String?
    let actions: [TouchMenuAction]
    let groups: [[TouchMenuItem]]

    /// The card of channel `name`, its `members` as held (nil while they are read), `shown` now, Knowledge's row drawn where it is
    /// wired.
    init(name: String, members: [Member]?, shown: Shown, knowledge: Bool) {
        title = "# " + name
        detail = Self.detail(members: members)
        actions = [
            TouchMenuAction(id: ID.add, symbol: .addPerson, title: "Add"),
            TouchMenuAction(id: ID.search, symbol: .lens, title: "Search"),
        ]
        var views = [
            TouchMenuItem(id: ID.threads, symbol: .bubble, title: "Threads", isCurrent: shown == .threads),
            TouchMenuItem(id: ID.board, symbol: .board, title: TaskWords.board, isCurrent: shown == .board),
        ]
        if knowledge { views.append(TouchMenuItem(id: ID.knowledge, symbol: .knowledge, title: "Knowledge")) }
        let count = members.map(Self.present).map(\.count) ?? 0
        groups = [
            views,
            [
                TouchMenuItem(id: ID.people, symbol: .people, title: ThreadWords.members, value: count > 0 ? String(count) : nil, goes: true),
                TouchMenuItem(id: ID.environment, symbol: .environment, title: "Environment", goes: true),
            ],
        ]
    }

    /// "6 people · 3 agents", each part only where it counts someone; nil where none does or the members are not read.
    static func detail(members: [Member]?) -> String? {
        guard let members else { return nil }
        let present = Self.present(members)
        let people = present.filter { $0.kind == .known(.person) }.count
        let agents = present.count - people
        let parts = [
            people > 0 ? "\(people) \(people == 1 ? "person" : "people")" : nil,
            agents > 0 ? "\(agents) \(agents == 1 ? "agent" : "agents")" : nil,
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The members who have not left, of a kind this app knows.
    private static func present(_ members: [Member]) -> [Member] {
        members.filter { member in
            guard !member.left, case let .known(kind) = member.kind else { return false }
            return kind == .person || kind == .agent || kind == .companyAgent
        }
    }
}
