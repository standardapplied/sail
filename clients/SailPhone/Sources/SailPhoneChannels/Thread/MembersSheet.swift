import SailAPI
import SailDesign
import SailPhoneSession
import SailSession
import SailTouchLook
import SwiftUI

/// People and agents: who is in a thread (the person first, each person saying whether their replies direct the thread's agents or
/// comment, each agent whether it is working, next or queued), and below, the people of the channel the thread is in who are not yet
/// in it, each with Add. Redrawn by the thread, its channel's people and the adds in flight, not by the conversation.
struct MembersSheet: View {
    let session: PhoneSession
    let thread: String
    @State private var adding: [String: ClientID] = [:]
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    private var store: SessionStore {
        session.store
    }

    var body: some View {
        NavigationStack {
            Watching(session, [.thread, .threads, .people, .connection]) { store in
                let screen = store.openThread == thread ? store.threadScreen(now: Date()) : nil
                let channel = store.held(thread: thread)?.channelID
                List {
                    if let members = screen?.members {
                        Section("People") {
                            ForEach(Array(members.people.enumerated()), id: \.offset) { _, person in row(person.name + (person.you ? " (you)" : ""), person.said) }
                        }
                        if !members.agents.isEmpty {
                            Section("Agents") {
                                ForEach(Array(members.agents.enumerated()), id: \.offset) { _, agent in row(agent.name, agent.said) }
                            }
                        }
                    }
                    if let channel { addable(to: channel) }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(Color(look.surface))
                .task(id: channel) {
                    guard let channel else { return }
                    store.readCandidates(of: channel)
                }
            }
            .navigationTitle("People and agents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onDisappear { store.closeCandidates() }
        .accessibilityIdentifier("members-sheet")
    }

    private func row(_ name: String, _ said: String?) -> some View {
        HStack {
            Text(name).sailText(.label).foregroundStyle(Color(look.text))
            Spacer()
            if let said { Text(said).sailText(.small).foregroundStyle(Color(look.textSecondary)) }
        }
        .frame(minHeight: Look.Size.bar)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func addable(to channel: String) -> some View {
        switch store.addable(to: channel) {
        case let .success(people)? where !people.isEmpty:
            Section("Add to the channel") {
                ForEach(people, id: \.id) { person in
                    HStack {
                        Text(person.name).sailText(.label).foregroundStyle(Color(look.text))
                        Spacer()
                        switch AddState(adding[person.id].flatMap { store.outcome(of: $0) }) {
                        case .none:
                            Button("Add") { adding[person.id] = store.add(person.id, to: channel) }
                                .sailText(.labelStrong)
                                .accessibilityLabel("Add \(person.name)")
                        case .adding:
                            Text("Adding…").sailText(.small).foregroundStyle(Color(look.textSecondary))
                        case .added:
                            Text("Added").sailText(.small).foregroundStyle(Color(look.textSecondary))
                        case let .refused(words):
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(words).sailText(.small).foregroundStyle(Color(look.error)).multilineTextAlignment(.trailing)
                                // Nothing was done: asked again as a new add.
                                Button("Try again") {
                                    if let client = adding[person.id] { store.discard(client) }
                                    adding[person.id] = store.add(person.id, to: channel)
                                }
                                .sailText(.labelStrong)
                            }
                        case let .unconfirmed(words):
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(words).sailText(.small).foregroundStyle(Color(look.error)).multilineTextAlignment(.trailing)
                                // The server may have it: asked again under the same name, which it takes as the same add.
                                Button("Ask again") { if let client = adding[person.id] { store.retry(client) } }
                                    .sailText(.labelStrong)
                            }
                        }
                    }
                    .frame(minHeight: Look.Size.bar)
                }
            }
        case let .failure(error)?:
            Section {
                Text(error.description).sailText(.small).foregroundStyle(Color(look.error))
                if error.mayTryAgain { Button(Said.tryAgain) { store.readCandidates(of: channel) }.sailText(.labelStrong) }
            }
        default:
            EmptyView()
        }
    }
}

/// Where a person's add stands, as the sheet says it and what it offers: Add, nothing while it is on its way, nothing once the
/// server has it, Try again where it did nothing, Ask again where it may have.
enum AddState: Equatable {
    case none, adding, added
    case refused(String)
    case unconfirmed(String)

    init(_ outcome: CommandOutcome?) {
        switch outcome {
        case nil: self = .none
        case .underWay?: self = .adding
        case .made?: self = .added
        case let .refused(words)?: self = .refused(words)
        case let .unconfirmed(words)?: self = .unconfirmed(words)
        }
    }
}
