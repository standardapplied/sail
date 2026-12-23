import SailAPI
import SailDesign
import SailPhoneSession
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The agents a thread can take: its channel's agents and company agents that take no part in it yet, by name; a paused company
/// agent listed but not offered, saying so (the server refuses it, WIRE.md 4zf). Pure over what the store holds.
struct AgentChoices: Equatable {
    struct Choice: Equatable, Identifiable {
        let id: String
        let name: String
        let face: PeopleRoster.Face
        let paused: Bool
    }

    let choices: [Choice]
    /// The channel has agents, all of them in the thread already.
    let allIn: Bool

    init(members: [Member], thread: ChannelThread?) {
        let taking = Set((thread?.agents ?? []).map(\.id) + [thread?.agent?.id].compactMap(\.self))
        let agents = members.filter { !$0.left && ($0.kind == .known(.agent) || $0.kind == .known(.companyAgent)) }
        choices = agents.filter { !taking.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { member in
                let company = member.kind == .known(.companyAgent)
                return Choice(
                    id: member.id, name: member.name,
                    face: company ? .companyAgent(member.name) : .agent(member.name, harness: member.harness?.rawValue ?? member.id),
                    paused: company && member.status == .known(.paused)
                )
            }
        allIn = choices.isEmpty && !agents.isEmpty
    }
}

/// Add agents, pushed in People and agents over a thread: the agents of its channel that take no part in it, each with Add, which
/// adds it to the thread (`POST /v1/threads/{t}/agents`). Add stands off while it is on its way; the server's refusal is said in its
/// words with Try again; an add whose answer never came offers Ask again, the same request; added, the row leaves the list, as the
/// thread now holds it, and the sheet's roster and the bar's pile follow. Adding people stays the channel's, on a page of its own.
struct AddAgentsView: View {
    let session: PhoneSession
    let thread: String
    let channel: String
    @Environment(\.look) private var look

    var body: some View {
        Watching(session, [.threads, .thread, .connection]) { store in
            let choices = AgentChoices(members: store.members[channel] ?? [], thread: store.held(thread: thread))
            List {
                Section {
                    if choices.choices.isEmpty {
                        Text(choices.allIn ? PeopleWords.everyAgentIn : PeopleWords.noAgents)
                            .sailText(.small)
                            .foregroundStyle(Color(look.textSecondary))
                            .pickListRow(look)
                    }
                    ForEach(choices.choices) { choice in row(choice, store: store).pickListRow(look) }
                } header: {
                    SheetSectionHead(PeopleWords.agents)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(look.surface))
        }
        .onDisappear { session.store.letGoAgentAdds(to: thread) }
        .navigationTitle(PeopleWords.addAgents)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("members-add-agents-page")
    }

    private func row(_ choice: AgentChoices.Choice, store: SessionStore) -> some View {
        let outcome = store.outcome(ofAdding: choice.id, to: thread)
        return HStack(spacing: Look.Space.m) {
            PeopleFaceView(face: choice.face, side: Look.Size.railTile)
            VStack(alignment: .leading, spacing: 0) {
                Text(choice.name).sailText(.label).foregroundStyle(Color(look.text)).lineLimit(1)
                if choice.paused {
                    Text(PeopleWords.paused).sailText(.small).foregroundStyle(Color(look.textSecondary))
                }
                switch outcome {
                case let .refused(words)?, let .unconfirmed(words)?:
                    Text(words).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                default: EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !choice.paused { act(choice, outcome: outcome, store: store) }
        }
        .frame(minHeight: Look.Size.rowTwoLine)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("members-add-agent-\(choice.id)")
    }

    private func act(_ choice: AgentChoices.Choice, outcome: CommandOutcome?, store: SessionStore) -> some View {
        let busy = outcome == .underWay
        let words = switch outcome {
        case .refused?: PeopleWords.tryAgain
        case .unconfirmed?: PeopleWords.askAgain
        default: PeopleWords.add
        }
        return Button { store.addAgent(choice.id, to: thread) } label: {
            HStack(spacing: Look.Space.s) {
                if busy { ProgressView().controlSize(.small).tint(Color(look.text)) }
                Text(busy ? PeopleWords.adding : words).lineLimit(1).fixedSize()
            }
        }
        .buttonStyle(CardButtonStyle(kind: .quiet, look: look, outlined: true))
        .disabled(busy)
        .accessibilityLabel(busy ? PeopleWords.adding + " " + choice.name : words + " " + choice.name)
    }
}

extension View {
    /// A row of the sheet's pick lists: no system separator, the sheet's inset, its surface. To be the shared `pickRow(on:)`.
    func pickListRow(_ look: Look) -> some View {
        listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: Look.Space.l, bottom: 0, trailing: Look.Space.l))
            .listRowBackground(Color(look.surface))
    }
}
