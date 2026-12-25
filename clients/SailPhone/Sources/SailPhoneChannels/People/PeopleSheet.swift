import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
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
/// Resume; a harness the person is signed out of, Sign in (its sheet over this one where the server drives it, else this sheet goes and
/// its terminal opens); and at the foot Add people, a page
/// of its own in the sheet. It has no title on the page, its section heads saying what it lists; VoiceOver is told its name. The agents' list is read once as it shows and let go as it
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
    /// Its watch of the channel's members, which it alone ends.
    @State private var watch: Int?
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @Environment(\.phoneShell) private var shell
    /// Whether the sheet still shows, which a sign-in's late answer asks before it takes the person to its terminal.
    @State private var still = StillShown()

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
                    view: { routine in
                        dismiss()
                        shell?.push(.agent(routine))
                    },
                    retry: { store.readCompanyAgents() }, still: still, letGo: { dismiss() }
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
        .guidedSignIns(Self.signInHost)
        .environment(\.signInHost, Self.signInHost)
        .task(id: channel) {
            session.store.readCompanyAgents()
            if let channel { watch = session.store.watchMembers(of: channel) }
            if adding, path.isEmpty, let first = AddPeoplePage.offered(channel: channel, named: channelName(session.store), thread: here).first { path = [first] }
        }
        .onDisappear {
            still.shown = false
            session.store.closeCompanyAgents()
            if let watch { session.store.unwatchMembers(watch) }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier("members-sheet")
    }

    /// Where a Sign in pressed on the sheet shows its sheet: over this one, which the app's own could not stand on.
    static let signInHost = SignInHost("people")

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

/// View agent, at the end of a company agent's row: a quiet info glyph in a finger's 44 pt, opening the agent's own page; the row's tap
/// still opens its thread, as the owner ruled.
struct ViewAgentButton: View {
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            Image(systemName: Symbol.info.rawValue)
                .sailSymbol(.s)
                .foregroundStyle(Color(look.textTertiary))
                .frame(minWidth: Look.Size.bar, minHeight: Look.Size.bar)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip(PeopleWords.viewAgent)
        .accessibilityLabel(PeopleWords.viewAgent)
        .accessibilityIdentifier("members-view-agent")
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

/// The list of the sheet, pure over the roster: People, Agents (and why what they do is not said, with Try again, where the agents'
/// list could not be read), under the grabber with room to breathe. Lazy, so a channel of hundreds of members draws only what is in
/// sight.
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
    /// Opens a company agent's own page over the place the sheet is over, the sheet let go first.
    let view: @MainActor (String) -> Void
    let retry: () -> Void
    /// Whether the sheet still shows, and how it is let go: a sign-in's terminal is opened in its place.
    let still: StillShown
    let letGo: @MainActor () -> Void
    @Environment(\.look) private var look
    @Environment(\.agentSignIns) private var signIns

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let roster {
                    if !roster.people.isEmpty {
                        SheetSectionHead(PeopleWords.people)
                        TimelineView(.everyMinute) { timeline in
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(roster.people, id: \.id) { person in
                                    let said = person.said(now: timeline.date)
                                    PeopleRow(face: person.face, name: person.name, said: said)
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
                                ForEach(roster.agents, id: \.id) { agent in
                                    agentRow(agent, now: timeline.date)
                                }
                            }
                        }
                        if let agentsFailed { failed(agentsFailed) }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: PeopleMeasure.rowHeight)
                        .accessibilityLabel("Loading")
                }
                ForEach(Array(adds.enumerated()), id: \.element) { index, page in addRow(page, first: index == 0) }
            }
            .padding(.horizontal, PeopleMeasure.side)
            .padding(.top, PeopleMeasure.underGrabber)
            .padding(.bottom, PeopleMeasure.side)
        }
        .background(Color(look.surface))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(PeopleWords.title)
    }

    /// A row of the list's foot: a page of its own in the sheet; a hairline over the first.
    private func addRow(_ page: AddPeoplePage, first: Bool) -> some View {
        NavigationLink(value: page) {
            HStack(spacing: PeopleMeasure.faceGap) {
                Image(systemName: "plus")
                    .sailSymbol(TouchIcon.row, weight: .regular)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: PeopleMeasure.face)
                Text(page.words)
                    .sailText(.labelStrong)
                    .foregroundStyle(Color(look.text))
                Spacer(minLength: 0)
            }
            .frame(minHeight: PeopleMeasure.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { if first { Rectangle().fill(Color(look.separator)).frame(height: Look.hairline) } }
        .padding(.top, first ? Look.Space.s : 0)
        .accessibilityIdentifier(page.thread == nil ? "members-add" : "members-add-agents")
    }

    /// An agent's row: a tap opens its desk where it keeps one (not the thread the sheet is over); a paused company agent offers
    /// Resume at its end, busy while it is on its way, the server's refusal said under it in its words; a harness the person is signed
    /// out of offers Sign in, the same way. To VoiceOver one sentence, its desk the row's action and Resume a named one.
    private func agentRow(_ agent: PeopleRoster.Agent, now: Date) -> some View {
        let company = agent.face.isCompanyAgent
        let desk = agent.opens(from: here)
        let outcome = resumes[agent.id]
        let busy = outcome == .underWay
        let refusal: String? = switch outcome {
        case let .refused(words)?, let .unconfirmed(words)?: words
        default: nil
        }
        let said = agent.said(now: now)
        let signIn = agent.signsIn.flatMap { harness in signIns.map { (harness: harness, doors: $0) } }
        return PeopleRow(face: agent.face, name: agent.name, said: said, why: agent.why, leads: desk != nil && !agent.resumable && !company) {
            RowRefusal(words: refusal)
            if let harness = agent.signsIn { SignInLine(harness: harness) }
        } offer: {
            if agent.resumable {
                RowButton(PeopleWords.resume, busy: busy) { resume(agent.id) }
                    .accessibilityIdentifier("members-resume")
            } else if let harness = agent.signsIn {
                SignInButton(harness: harness, named: agent.signsInNamed ?? agent.name, still: still, opened: letGo)
            }
            if company { ViewAgentButton { view(agent.id) } }
        }
        .onTapGesture { if let desk { open(desk) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PeopleWords.spoken(
            name: agent.name, kind: PeopleWords.agent, lines: [said, agent.why, refusal, signIn.flatMap { Self.said($0.doors.standing(of: $0.harness, in: nil)) }]
        ))
        .accessibilityAddTraits(desk == nil ? [] : .isButton)
        .accessibilityHint(desk == nil ? "" : PeopleWords.opensDesk)
        .accessibilityAction { if let desk { open(desk) } }
        .accessibilityActions {
            if company { Button(PeopleWords.viewAgent) { view(agent.id) } }
            if agent.resumable, !busy { Button(PeopleWords.resume) { resume(agent.id) } }
            if !agent.resumable, let signIn, signIn.doors.standing(of: signIn.harness, in: nil) != .asking {
                Button(SignInWords.spoken(agent.signsInNamed ?? agent.name, standing: signIn.doors.standing(of: signIn.harness, in: nil))) {
                    signIn.doors.signIn(to: signIn.harness, named: agent.signsInNamed ?? agent.name, thread: nil, host: PeopleSheet.signInHost, still: { [still] in still.shown }, opened: letGo)
                }
            }
        }
        .accessibilityIdentifier("members-agent-\(agent.id)")
    }

    /// What VoiceOver hears of a sign-in on the row: that it is on its way or open, or why it did not open.
    private static func said(_ standing: SignInStanding?) -> String? {
        switch standing {
        case .asking?, .open?: SignInWords.signingIn
        case let standing?: standing.why
        case nil: nil
        }
    }

    private func failed(_ error: SailError) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            Text(PeopleWords.agentsUnread + " " + error.description)
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Look.Space.s)
            if error.mayTryAgain { RowButton(Said.tryAgain, action: retry) }
        }
    }
}
