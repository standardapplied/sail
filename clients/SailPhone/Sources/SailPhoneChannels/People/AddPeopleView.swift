import SailAPI
import SailDesign
import SailPhoneSession
import SailSession
import SailTouchLook
import SwiftUI

/// Add people, pushed in People and agents: the people of the company who are not in the channel, each with Add, read once as it
/// shows and let go as it goes (WIRE.md 4f). An add is one request: Add stands off while it is on its way, the server's refusal is
/// said in its words with Try again, and an add whose answer never came offers Ask again under the same name. Agents are not added
/// here: a channel's agents are the harnesses its Environment offers, and a thread takes one on its own page (``AddAgentsView``).
struct AddPeopleView: View {
    let session: PhoneSession
    let channel: String
    /// Its title: Add people, or from a thread, Add to the channel.
    var title = PeopleWords.addPeople
    @State private var adding: [String: ClientID] = [:]
    @Environment(\.look) private var look

    private var store: SessionStore {
        session.store
    }

    var body: some View {
        Watching(session, [.threads, .connection]) { store in
            List {
                switch store.addable(to: channel) {
                case let .success(people)? where people.isEmpty:
                    Text("Everyone is in this channel.").sailText(.small).foregroundStyle(Color(look.textSecondary)).pickListRow(look)
                case let .success(people)?:
                    ForEach(people, id: \.id) { row($0).pickListRow(look) }
                case let .failure(error)?:
                    Text(error.description).sailText(.small).foregroundStyle(Color(look.error)).pickListRow(look)
                    if error.mayTryAgain { Button(Said.tryAgain) { store.readCandidates(of: channel) }.sailText(.labelStrong).pickListRow(look) }
                case nil:
                    ProgressView().frame(maxWidth: .infinity, minHeight: Look.Size.bar).accessibilityLabel("Loading").pickListRow(look)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(look.surface))
        }
        .task(id: channel) { store.readCandidates(of: channel) }
        .onDisappear { store.closeCandidates() }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("members-add-page")
    }

    private func row(_ person: Candidate) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(person.name).sailText(.label).foregroundStyle(Color(look.text))
                Text("@" + person.handle).sailText(.small).foregroundStyle(Color(look.textSecondary))
            }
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
        .frame(minHeight: Look.Size.rowTwoLine)
    }
}

/// Where a person's add stands, as the page says it and what it offers: Add, nothing while it is on its way, nothing once the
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
