import Foundation
import SailAPI
import SailDesign
import Testing

/// What a channel's sidebar row, its members and its header say, read from the wire, and how
/// they are drawn.
@Suite struct ChannelsTests {
    /// A channel's row: its name in the secondary ink and regular while read, semibold in full ink
    /// while unread or chosen or under the pointer; its agents paused said at its end; one an event
    /// sent to everyone carries (no `unread`) is read. This Mac is the same row, led by its laptop.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aChannelsRowIsStrongWhileUnread(_ name: String, _ look: Look) {
        let read = ChannelRow(Channel(id: "c", name: "app", agentsPaused: false, unread: false))
        let unread = ChannelRow(Channel(id: "c", name: "acme", agentsPaused: true, unread: true))
        #expect(read == ChannelRow(name: "app") && unread == ChannelRow(name: "acme", unread: true, agentsPaused: true))
        #expect(!ChannelRow(Channel(id: "c", name: "app", agentsPaused: false, unread: nil)).unread)
        #expect(read.style(strong: false) == .label && read.ink(strong: false, look: look) == look.textSecondary, "\(name)")
        #expect(read.style(strong: true) == .labelStrong && read.ink(strong: true, look: look) == look.text, "\(name)")
        #expect(unread.style(strong: false) == .labelStrong && unread.ink(strong: false, look: look) == look.text, "\(name)")
        #expect(read.note == nil && unread.note == "Agents paused")
        #expect(read.icon == nil && ChannelRow.sign == "#")
        #expect(ChannelRow.thisMac(unread: true) == ChannelRow(name: "This Mac", place: .thisMac, unread: true) && ChannelRow.thisMac().icon == .laptop)
    }

    /// The members: the person first and said to be them, then the others by name; those who left
    /// neither listed nor counted; agents after, each for its person where it acts for one; the
    /// count of people alone.
    @Test func aChannelsMembersArePeopleThenAgents() {
        func member(_ id: String, _ name: String, kind: Member.Kind = .person, left: Bool = false, for person: String? = nil) -> Member {
            Member(channelID: "app", kind: .known(kind), id: id, name: name, left: left, forPerson: person)
        }
        let listed = [
            member("maxi", "Maxi"), member("claude-code", "Claude", kind: .agent, for: "ada"), member("grace", "Grace"), member("ada", "Ada"),
            member("bo", "Bo", left: true), member("codex", "Codex", kind: .agent), member("gone", "Gone", kind: .agent, left: true),
        ]
        let members = ChannelMembers(listed, me: "ada", name: { ["ada": "Ada"][$0] ?? $0 })
        #expect(members.people == [.init(name: "Ada", you: true), .init(name: "Grace"), .init(name: "Maxi")])
        #expect(members.agents == ["Claude, for Ada", "Codex"])
        #expect(members.count == 3 && members.said == "3")
        let alone = ChannelMembers([member("ada", "Ada")], me: "ada", name: { $0 })
        #expect(alone.people == [.init(name: "Ada", you: true)] && alone.agents.isEmpty && alone.said == "1")
        #expect(ChannelWords.members == "Members" && ChannelWords.people == "People" && ChannelWords.agents == "Agents" && ChannelWords.you == "You")
    }

    /// The header says nothing while live and a word otherwise; only Reconnecting is under way.
    @Test func theConnectionSaysAWordOnlyWhileNotLive() {
        #expect(ChannelConnection.allCases.map(\.said) == [nil, "Reconnecting", "Signed out", "Update Sail"])
        #expect(ChannelConnection.allCases.map(\.working) == [false, true, false, false])
        #expect(ChannelWords.newThread == "New Thread")
    }

    /// The header's measures are the system's: the header bar's height, the threads' rows' insets,
    /// a small control, a sidebar tile's slot for the sign, the bar's heading style.
    @Test func theHeadersMeasuresAreSteps() {
        #expect(ChannelHeaderMeasure.height == Look.Size.bar && ChannelHeaderMeasure.leading == RowStyle.list.leading && ChannelHeaderMeasure.trailing == RowStyle.list.trailing)
        #expect(ChannelHeaderMeasure.control == .small && ChannelHeaderMeasure.sign == TilePaint.side && ChannelHeaderMeasure.gap == Look.Space.s)
        #expect(ChannelHeaderMeasure.title == TextStyle.body.weighted(.semibold) && ChannelHeaderMeasure.word == .small)
    }

    /// The people icon is Lucide's `users` on the design's grid: the head in front a whole circle,
    /// the one behind an arc clear of it by more than the line is wide.
    @Test func thePeopleIconIsTwoPeople() {
        let strokes = LineIcon.people.strokes
        #expect(strokes.first == .circle(.init(9, 7.5), radius: 3.5) && strokes.count == 9)
        #expect(strokes.contains(.arc(.init(15, 7.5), radius: 3.5, from: -70, to: 70)))
        #expect(15 + 3.5 * cos(70 * Double.pi / 180) - (9 + 3.5) > LineIcon.width && !LineIcon.people.mirrors)
    }
}
