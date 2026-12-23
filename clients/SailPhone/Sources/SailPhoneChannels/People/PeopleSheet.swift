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
/// of each and, where an agent keeps a desk in this channel, the way to it; and at the foot Add people, a page of its own in the
/// sheet. The agents' list is read once as it shows and let go as it goes; the members it lists are the channel's, held already.
/// Live while it is up, redrawn by the members, the channel's threads, the thread and the agents' list, not by the conversation.
struct PeopleSheet: View {
    let session: PhoneSession
    let place: PeoplePlace
    /// Opens a thread, by its id: the sheet is let go first.
    let open: @MainActor (String) -> Void
    @State private var detent: PresentationDetent
    @Environment(\.look) private var look

    init(session: PhoneSession, place: PeoplePlace, large: Bool = false, open: @escaping @MainActor (String) -> Void) {
        self.session = session
        self.place = place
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
        NavigationStack {
            Watching(session, [.threads, .thread, .me, .agents, .connection]) { store in
                PeopleSheetList(roster: roster(store), agentsFailed: agentsFailed(store), here: here, add: channel.map { AddPeoplePage(channel: $0, fromThread: here != nil) }, open: open) {
                    store.readCompanyAgents()
                }
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: AddPeoplePage.self) { page in AddPeopleView(session: session, channel: page.channel, title: page.words) }
            }
            .background(Color(look.surface))
        }
        .task { session.store.readCompanyAgents() }
        .onDisappear { session.store.closeCompanyAgents() }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier("members-sheet")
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
            guard let members = model.screen()?.members, let channel = model.held?.channelID else { return nil }
            return PeopleRoster(thread: members, members: model.members, desks: PeopleRoster.desks(in: store.threads[channel] ?? []), agents: agents)
        }
    }

    private func agentsFailed(_ store: SessionStore) -> SailError? {
        if case let .failed(error)? = store.companyAgents { error } else { nil }
    }
}

/// The page Add people pushes in the sheet, by the channel it adds to; from a thread it says that it adds to the channel.
struct AddPeoplePage: Hashable {
    let channel: String
    let fromThread: Bool

    var words: String {
        fromThread ? PeopleWords.addToChannel : PeopleWords.addPeople
    }
}

/// The list of the sheet, pure over the roster: its title, People, Agents (and why what they do is not said, with Try again, where
/// the agents' list could not be read). Lazy, so a channel of hundreds of members draws only what is in sight.
private struct PeopleSheetList: View {
    let roster: PeopleRoster?
    let agentsFailed: SailError?
    let here: String?
    /// Where Add people leads; none where there is no channel to add to.
    let add: AddPeoplePage?
    let open: @MainActor (String) -> Void
    let retry: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(PeopleWords.title)
                    .sailText(.panelTitle)
                    .foregroundStyle(Color(look.text))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, Look.Space.l)
                if let roster {
                    if !roster.people.isEmpty {
                        head(PeopleWords.people)
                        ForEach(Array(roster.people.enumerated()), id: \.element.id) { index, person in
                            PeopleRow(face: person.face, name: person.name, said: person.said, rule: index > 0)
                        }
                    }
                    if !roster.agents.isEmpty || agentsFailed != nil {
                        head(PeopleWords.agents)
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
                if let add { addRow(add) }
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.bottom, Look.Space.xl)
        }
        .background(Color(look.surface))
    }

    /// The list's foot: Add people, its own page in the sheet.
    private func addRow(_ page: AddPeoplePage) -> some View {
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
        .overlay(alignment: .top) { Rectangle().fill(Color(look.separator)).frame(height: Look.hairline) }
        .padding(.top, Look.Space.s)
        .accessibilityIdentifier("members-add")
    }

    @ViewBuilder
    private func agentRow(_ agent: PeopleRoster.Agent, rule: Bool, now: Date) -> some View {
        let row = PeopleRow(face: agent.face, name: agent.name, said: agent.said(now: now), rule: rule, leads: agent.desk != nil && agent.desk != here)
        if let desk = agent.desk, desk != here {
            Button { open(desk) } label: { row }
                .buttonStyle(.plain)
                .accessibilityHint("Opens its desk")
                .accessibilityIdentifier("members-agent-\(agent.id)")
        } else {
            row.accessibilityIdentifier("members-agent-\(agent.id)")
        }
    }

    private func head(_ words: String) -> some View {
        Text(words)
            .sailText(.small.weighted(.semibold))
            .foregroundStyle(Color(look.textSecondary))
            .padding(.top, Look.Space.l)
            .padding(.bottom, Look.Space.xs)
            .accessibilityAddTraits(.isHeader)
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

/// A row of the sheet: the member's face, their name and the line under it, a chevron where a tap leads somewhere; a hairline over
/// every row but a section's first.
private struct PeopleRow: View {
    let face: PeopleRoster.Face
    let name: String
    let said: String?
    let rule: Bool
    var leads = false
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.m) {
            PeopleFaceView(face: face, side: Look.Size.railTile)
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .sailText(.label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                if let said {
                    Text(said)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
        .accessibilityElement(children: .combine)
    }
}
