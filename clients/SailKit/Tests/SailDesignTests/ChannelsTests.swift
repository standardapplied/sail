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
        #expect(read.note == nil && unread.note == nil && ChannelRow(name: "new", pending: true, unconfirmed: true).note == "Not confirmed")
        #expect(read.status == nil && read.said == "app")
        #expect(unread.status == Status(.paused, said: "Agents paused") && unread.said == "acme, Agents paused", "its agents paused are its glyph, said on hover")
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

    /// New Channel offers Create only for a name that keeps the wire's rule, and after an outcome not known, while nothing is under
    /// way and something can be created; under the field it says the refusal, that the outcome is not known, else what the name
    /// breaks and the name that would keep it (none for one too long); the connection's word when nothing can be created.
    @Test func newChannelCreatesOnlyANameThatKeepsTheRule() {
        #expect(NewChannelFacts(name: "design").creates && NewChannelFacts(name: "design").error == nil && NewChannelFacts(name: "design").remedy == nil)
        #expect(!NewChannelFacts(name: "").creates && NewChannelFacts(name: "").error == nil && NewChannelFacts(name: "").editable)
        #expect(!NewChannelFacts(name: "design", stage: .creating).creates && !NewChannelFacts(name: "design", stage: .creating).editable)
        let broken = NewChannelFacts(name: "Design Team")
        #expect(!broken.creates && broken.error == "Lowercase letters, digits and dashes only." && broken.remedy == "Try design-team.")
        #expect(NewChannelFacts(name: "-ops").error == "Start with a letter or a digit." && NewChannelFacts(name: "-ops").remedy == "Try ops.")
        let long = NewChannelFacts(name: String(repeating: "a", count: 65))
        #expect(long.error == "At most 64 characters." && long.remedy == nil)
        #expect(NewChannelFacts(name: "---").remedy == nil && NewChannelFacts(name: "!").remedy == nil)
        let refused = NewChannelFacts(name: "app", stage: .refused("Channel name 'app' is already taken."))
        #expect(refused.creates && refused.editable && refused.error == "Channel name 'app' is already taken." && refused.remedy == nil)
        let unknown = NewChannelFacts(name: "design", stage: .unconfirmed)
        #expect(unknown.creates && !unknown.editable && unknown.error == "Not known whether it was made." && unknown.remedy == "Create asks again.")
        let closed = NewChannelFacts(name: "design", closed: "Signed out")
        #expect(!closed.creates && !closed.editable && closed.help == "Signed out" && closed.error == nil)
        #expect(ChannelRow(name: "design", pending: true, unconfirmed: true).note == "Not confirmed" && ChannelRow(name: "design", pending: true).note == nil)
    }

    /// Add People lists who can be added by name, those of one name by id, kept to the filter over names and handles whatever its
    /// case and accents; its place says why it lists no one; Add is offered only for a person chosen among those listed, and after an
    /// outcome not known; and under the filter it says the refusal, that the outcome is not known, or the connection's word.
    @Test func addPeopleAddsOnlyAPersonChosenAmongThoseListed() {
        let zoe = Candidate(id: "3", name: "Zoë", handle: "zed"), ann = Candidate(id: "2", name: "ann", handle: "anna"), bob = Candidate(id: "1", name: "Bob", handle: "robert")
        let twin = Candidate(id: "0", name: "Bob", handle: "bobby"), people = AddPeopleFacts.People.read([zoe, ann, bob, twin])
        #expect(AddPeopleFacts(people: people).listed == [ann, twin, bob, zoe] && AddPeopleFacts(people: people).place == .rows)
        #expect(AddPeopleFacts(people: people, filter: "ZOE").listed == [zoe] && AddPeopleFacts(people: people, filter: " rob ").listed == [bob])
        #expect(AddPeopleFacts(people: people, filter: "bob").listed == [twin, bob] && AddPeopleFacts(people: people, filter: "q").listed.isEmpty)
        #expect(AddPeopleFacts(people: people, filter: "q").place == .said("No one matches.") && AddPeopleFacts(people: .read([])).place == .said("Everyone is already here."))
        #expect(AddPeopleFacts(people: .reading).place == .reading && AddPeopleFacts(people: .reading).listed.isEmpty && !AddPeopleFacts(people: .reading, chosen: "1").adds)
        #expect(AddPeopleFacts(people: .failed("gone", again: "Try Again")).place == .failed("gone", again: "Try Again"))
        let none = AddPeopleFacts(people: people), chosen = AddPeopleFacts(people: people, chosen: "1")
        #expect(!none.adds && none.editable && none.error == nil && none.remedy == nil && none.help == nil)
        #expect(chosen.adds && chosen.editable && !AddPeopleFacts(people: people, filter: "zo", chosen: "1").adds, "one the filter hides is not added")
        let adding = AddPeopleFacts(people: people, chosen: "1", stage: .adding)
        #expect(!adding.adds && !adding.editable && adding.error == nil)
        let refused = AddPeopleFacts(people: people, chosen: "1", stage: .refused("Channel not found."))
        #expect(refused.adds && refused.editable && refused.error == "Channel not found." && refused.remedy == nil)
        let unsure = AddPeopleFacts(people: people, chosen: "1", stage: .refused("Channel not found."), unsure: true)
        #expect(unsure.adds && unsure.error == "Channel not found." && unsure.remedy == "Not known whether an earlier try added them.")
        #expect(AddPeopleFacts(people: people, chosen: "1", unsure: true).remedy == nil)
        let unknown = AddPeopleFacts(people: people, chosen: "1", stage: .unconfirmed)
        #expect(unknown.adds && !unknown.editable && unknown.error == "Not known whether they were added." && unknown.remedy == "Add asks again.")
        #expect(AddPeopleFacts(people: .read([]), stage: .unconfirmed).adds, "asked again though the person is listed no more")
        let closed = AddPeopleFacts(people: people, chosen: "1", stage: .unconfirmed, closed: "Signed out")
        #expect(!closed.adds && !closed.editable && closed.help == "Signed out")
        #expect(ChannelWords.addPeople == "Add People" && ChannelWords.add == "Add" && ChannelWords.adding == "Adding" && ChannelWords.filter == "Filter")
    }
}
