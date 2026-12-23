import SailAPI
import SailDesign
import SailPhoneSession
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// Where People and agents is opened from, which says whom it lists: a channel's members, or a thread's participants and agents.
enum PeoplePlace {
    case channel(String)
    case thread(ThreadModel)
}

/// People and agents, over a channel or a thread (``PeopleRoster``): the people, then the agents with the one line the server says
/// of each and, where an agent keeps a desk, the way to it (the sheet goes and the desk's thread opens); a paused company agent's
/// Resume; and at the foot Add people, a page of its own in the sheet. The agents' list is read once as it shows and let go as it
/// goes; the members it lists are the channel's, held already and kept live while it shows (``SessionStore/watchMembers(of:)``:
/// read again as the channel's open turns move, coalesced). Redrawn by the members, the channel's threads, the thread and the
/// agents' list, not by the conversation.
struct PeopleSheet: View {
    let session: PhoneSession
    let place: PeoplePlace
    /// Opens a thread, by its id: the sheet is let go first.
    let open: @MainActor (String) -> Void
    /// It opens on the first page its foot offers.
    private let adding: Bool
    @State private var detent: PresentationDetent
    @State private var path: [AddPeoplePage] = []
    @Environment(\.look) private var look

    init(session: PhoneSession, place: PeoplePlace, large: Bool = false, adding: Bool = false, open: @escaping @MainActor (String) -> Void) {
        self.session = session
        self.place = place
        self.adding = adding
        self.open = open
        _detent = State(initialValue: large ? .large : .medium)
    }

    private var channel: String? {
        switch place {
        case let .channel(id): id
        case let .thread(model): model.held?.channelID
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Watching(session, [.threads, .thread, .me, .agents, .connection]) { store in
                PeopleSheetList(
                    roster: roster(store), agentsFailed: agentsFailed(store), resumes: resumes(store), here: here,
                    adds: AddPeoplePage.offered(channel: channel, named: channelName(store), thread: here), open: open,
                    resume: { routine in if let channel { store.resume(routine: routine, in: channel) } },
                    retry: { store.readCompanyAgents() }
                )
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: AddPeoplePage.self) { page in
                    if let thread = page.thread {
                        AddAgentsView(session: session, thread: thread, channel: page.channel)
                    } else {
                        AddPeopleView(session: session, channel: page.channel, title: page.words)
                    }
                }
            }
            .background(Color(look.surface))
        }
        .task(id: channel) {
            session.store.readCompanyAgents()
            if let channel { session.store.watchMembers(of: channel) }
            if adding, path.isEmpty, let first = AddPeoplePage.offered(channel: channel, named: channelName(session.store), thread: here).first { path = [first] }
        }
        .onDisappear {
            session.store.closeCompanyAgents()
            if let channel { session.store.unwatchMembers(of: channel) }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier("members-sheet")
    }

    private func channelName(_ store: SessionStore) -> String? {
        channel.flatMap { id in store.me?.channels.first { $0.id == id }?.name }
    }

    /// The thread it is over, which no agent's desk row leads back to.
    private var here: String? {
        if case let .thread(model) = place { model.id } else { nil }
    }

    private func roster(_ store: SessionStore) -> PeopleRoster? {
        let agents = store.companyAgents?.list
        switch place {
        case let .channel(id):
            guard let members = store.members[id] else { return nil }
            return PeopleRoster(channel: members, me: store.me?.person.id, desks: PeopleRoster.desks(in: store.threads[id] ?? []), agents: agents)
        case let .thread(model):
            guard let members = model.people, let channel = model.held?.channelID else { return nil }
            return PeopleRoster(thread: members, members: model.members, desks: PeopleRoster.desks(in: store.threads[channel] ?? []), agents: agents)
        }
    }

    /// Where each resume of an agent stands, by its routine: few, so read whole.
    private func resumes(_ store: SessionStore) -> [String: CommandOutcome] {
        store.routineResumes.keys.reduce(into: [:]) { said, routine in said[routine] = store.outcome(ofResume: routine) }
    }

    private func agentsFailed(_ store: SessionStore) -> SailError? {
        if case let .failed(error)? = store.companyAgents { error } else { nil }
    }
}

/// A page the sheet's foot pushes: from a channel, Add people to it; from a thread, Add agents to the thread, and apart from it Add
/// people to the thread's channel, named, so the two are never taken for one another.
struct AddPeoplePage: Hashable {
    let channel: String
    /// The thread it adds agents to; none where it adds people to the channel.
    let thread: String?
    let words: String

    /// What a sheet over `channel` (named `named`), and over `thread` where it is a thread's, offers at its foot.
    static func offered(channel: String?, named: String?, thread: String?) -> [AddPeoplePage] {
        guard let channel else { return [] }
        guard let thread else { return [AddPeoplePage(channel: channel, thread: nil, words: PeopleWords.addPeople)] }
        return [
            AddPeoplePage(channel: channel, thread: thread, words: PeopleWords.addAgents),
            AddPeoplePage(channel: channel, thread: nil, words: PeopleWords.addPeople(to: named)),
        ]
    }
}

/// The list of the sheet, pure over the roster: its title, People, Agents (and why what they do is not said, with Try again, where
/// the agents' list could not be read). Lazy, so a channel of hundreds of members draws only what is in sight.
private struct PeopleSheetList: View {
    let roster: PeopleRoster?
    let agentsFailed: SailError?
    /// Where the person's resume of each paused agent stands, by its id.
    let resumes: [String: CommandOutcome]
    let here: String?
    /// Where the foot's rows lead: none where there is no channel to add to.
    let adds: [AddPeoplePage]
    let open: @MainActor (String) -> Void
    let resume: (String) -> Void
    let retry: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                SheetTitle(PeopleWords.title)
                if let roster {
                    if !roster.people.isEmpty {
                        SheetSectionHead(PeopleWords.people)
                        TimelineView(.everyMinute) { timeline in
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(roster.people.enumerated()), id: \.element.id) { index, person in
                                    let said = person.said(now: timeline.date)
                                    PeopleRow(face: person.face, name: person.name, said: said, rule: index > 0)
                                        .accessibilityElement(children: .ignore)
                                        .accessibilityLabel(PeopleWords.spoken(name: person.name, kind: PeopleWords.person, lines: [said]))
                                }
                            }
                        }
                    }
                    if !roster.agents.isEmpty || agentsFailed != nil {
                        SheetSectionHead(PeopleWords.agents)
                        TimelineView(.everyMinute) { timeline in
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(roster.agents.enumerated()), id: \.element.id) { index, agent in
                                    agentRow(agent, rule: index > 0, now: timeline.date)
                                }
                            }
                        }
                        if let agentsFailed { failed(agentsFailed) }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: Look.Size.rowTwoLine)
                        .accessibilityLabel("Loading")
                }
                ForEach(Array(adds.enumerated()), id: \.element) { index, page in addRow(page, first: index == 0) }
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.bottom, Look.Space.xl)
        }
        .background(Color(look.surface))
    }

    /// A row of the list's foot: a page of its own in the sheet; a hairline over the first.
    private func addRow(_ page: AddPeoplePage, first: Bool) -> some View {
        NavigationLink(value: page) {
            HStack(spacing: Look.Space.m) {
                Image(systemName: "plus")
                    .sailSymbol(TouchIcon.row, weight: .regular)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: Look.Size.railTile)
                Text(page.words)
                    .sailText(.labelStrong)
                    .foregroundStyle(Color(look.text))
                Spacer(minLength: 0)
            }
            .frame(minHeight: Look.Size.rowTwoLine)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { if first { Rectangle().fill(Color(look.separator)).frame(height: Look.hairline) } }
        .padding(.top, first ? Look.Space.s : 0)
        .accessibilityIdentifier(page.thread == nil ? "members-add" : "members-add-agents")
    }

    /// An agent's row: a tap opens its desk where it keeps one (not the thread the sheet is over); a paused company agent offers
    /// Resume at its end, busy while it is on its way, the server's refusal said under it in its words. To VoiceOver one sentence,
    /// its desk the row's action and Resume a named one.
    private func agentRow(_ agent: PeopleRoster.Agent, rule: Bool, now: Date) -> some View {
        let desk = agent.opens(from: here)
        let outcome = resumes[agent.id]
        let busy = outcome == .underWay
        let refusal: String? = switch outcome {
        case let .refused(words)?, let .unconfirmed(words)?: words
        default: nil
        }
        let said = agent.said(now: now)
        return PeopleRow(face: agent.face, name: agent.name, said: said, why: agent.why, refusal: refusal, rule: rule, leads: desk != nil && !agent.resumable) {
            if agent.resumable { ResumeButton(busy: busy) { resume(agent.id) } }
        }
        .onTapGesture { if let desk { open(desk) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PeopleWords.spoken(name: agent.name, kind: PeopleWords.agent, lines: [said, agent.why, refusal]))
        .accessibilityAddTraits(desk == nil ? [] : .isButton)
        .accessibilityHint(desk == nil ? "" : PeopleWords.opensDesk)
        .accessibilityAction { if let desk { open(desk) } }
        .accessibilityActions {
            if agent.resumable, !busy { Button(PeopleWords.resume) { resume(agent.id) } }
        }
        .accessibilityIdentifier("members-agent-\(agent.id)")
    }

    private func failed(_ error: SailError) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(PeopleWords.agentsUnread + " " + error.description)
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Look.Space.s)
            if error.mayTryAgain {
                Button(action: retry) {
                    Text(Said.tryAgain)
                        .sailText(.labelStrong)
                        .foregroundStyle(Color(look.text))
                        .frame(minHeight: Look.Size.bar)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A row of the sheet: the member's face, their name and the line under it, why under that where an agent is paused and the
/// server's refusal of its resume; at its end what it offers, or a chevron where a tap leads somewhere; a hairline over every row
/// but a section's first.
private struct PeopleRow<Offer: View>: View {
    let face: PeopleRoster.Face
    let name: String
    let said: String?
    var why: String?
    var refusal: String?
    let rule: Bool
    var leads = false
    @ViewBuilder var offer: Offer
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.m) {
            PeopleFaceView(face: face, side: Look.Size.railTile)
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .sailText(.label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                if let said { secondary(said) }
                if let why { secondary(why) }
                if let refusal {
                    Text(refusal)
                        .sailText(.small)
                        .foregroundStyle(Color(look.error))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            offer
            if leads {
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .sailSymbol(.xs, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, Look.Space.xs)
        .frame(minHeight: Look.Size.rowTwoLine)
        .overlay(alignment: .top) { if rule { Rectangle().fill(Color(look.separator)).frame(height: Look.hairline) } }
        .contentShape(Rectangle())
    }

    private func secondary(_ line: String) -> some View {
        Text(line)
            .sailText(.small)
            .foregroundStyle(Color(look.textSecondary))
            .lineLimit(1)
    }
}

extension PeopleRow where Offer == EmptyView {
    init(face: PeopleRoster.Face, name: String, said: String?, rule: Bool) {
        self.init(face: face, name: name, said: said, rule: rule) { EmptyView() }
    }
}

/// Resume, at a paused agent's row's end: the small outlined button, as a list's row offers one (a filled one is the Inbox row's
/// and the ask card's alone); while it is on its way, busy and not pressed again.
private struct ResumeButton: View {
    let busy: Bool
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.s) {
                if busy { ProgressView().controlSize(.small).tint(Color(look.text)) }
                Text(PeopleWords.resume).lineLimit(1).fixedSize()
            }
        }
        .buttonStyle(CardButtonStyle(kind: .quiet, look: look, outlined: true))
        .disabled(busy)
        .accessibilityIdentifier("members-resume")
    }
}
