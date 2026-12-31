import Foundation
import SailAPI
import SailPanels
import SailDesign
import Testing
@testable import SailPhoneChannels

/// The channel's menu card: its head says only the counts it has, its views with the one shown filled, Knowledge only once it is wired,
/// and its people and its Environment, each a page of its own.
struct ChannelMenuTests {
    static func member(_ id: String, _ kind: Member.Kind, left: Bool = false) -> Member {
        Member(channelID: "c", kind: .known(kind), id: id, name: "Name " + id, handle: id, left: left)
    }

    static let members = [
        member("p1", .person), member("p2", .person), member("gone", .person, left: true), member("a1", .agent), member("a2", .companyAgent),
    ]

    @Test func theHeadSaysOnlyTheCountsItHas() {
        #expect(ChannelMenuFacts.detail(members: Self.members) == "2 people · 2 agents")
        #expect(ChannelMenuFacts.detail(members: [Self.member("p1", .person)]) == "1 person")
        #expect(ChannelMenuFacts.detail(members: [Self.member("a1", .agent)]) == "1 agent")
        #expect(ChannelMenuFacts.detail(members: []) == nil)
        #expect(ChannelMenuFacts.detail(members: nil) == nil, "nothing is said while the members are read")
    }

    @Test func theViewsStandFirstWithTheOneShownFilledThenItsPeopleAndItsSetup() {
        let facts = ChannelMenuFacts(name: "deals", members: Self.members, shown: .board, knowledge: false)
        #expect(facts.title == "# deals" && facts.actions.map(\.title) == ["Add", "Search"])
        #expect(facts.groups.map { $0.map(\.id) } == [["threads", "board"], ["people", "setup"]])
        #expect(facts.groups.map { $0.map(\.isCurrent) } == [[false, true], [false, false]])
        #expect(facts.groups.map { $0.map(\.value) } == [[nil, nil], ["4", nil]] && facts.groups.map { $0.map(\.goes) } == [[false, false], [true, true]])
        let wired = ChannelMenuFacts(name: "deals", members: nil, shown: .threads, knowledge: true)
        #expect(wired.groups.map { $0.map(\.id) } == [["threads", "board", "knowledge"], ["people", "setup"]])
        #expect(wired.groups.last?.last?.title == ChannelSetupWords.title, "one way in: Environment is reached from there")
        #expect(wired.groups.map { $0.map(\.isCurrent) } == [[true, false, false], [false, false]])
        #expect(wired.groups.map { $0.map(\.value) } == [[nil, nil, nil], [nil, nil]], "no count while the members are read")
    }
}
