import SailAPI
import SailDesign
import SailPhoneSession
import SailSession
import SailTouchChat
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
    /// The skeleton of the read showed, so what takes its place fades in.
    @State private var arrived = false
    @Environment(\.look) private var look

    private var store: SessionStore {
        session.store
    }

    var body: some View {
        Watching(session, [.threads, .connection]) { store in
            let writes = WritesStanding(adding.map { ($0.key, store.outcome(of: $0.value)) })
            PeoplePage {
                SheetSectionHead(PeopleWords.people)
                switch store.addable(to: channel) {
                case let .success(people)? where people.isEmpty:
                    Text("Everyone is in this channel.").sailText(.small).foregroundStyle(Color(look.textSecondary))
                        .transition(TouchLoader.arrival(arrived))
                case let .success(people)?:
                    ForEach(people, id: \.id) { row($0).transition(TouchLoader.arrival(arrived)) }
                case let .failure(error)?:
                    VStack(alignment: .leading, spacing: Look.Space.xs) {
                        Text(error.description).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                        if error.mayTryAgain { RowButton(Said.tryAgain) { store.readCandidates(of: channel) } }
                    }
                    .transition(TouchLoader.arrival(arrived))
                case nil:
                    TouchLoader(Array(PeopleWords.skeleton.dropFirst()), waitsOn: PeopleWords.waitingOn, said: PeopleWords.reading) { arrived = true }
                }
            }
            .haptic(.done, trigger: writes, when: WritesStanding.took)
            .haptic(.refused, trigger: writes, when: WritesStanding.refused)
        }
        .task(id: channel) { store.readCandidates(of: channel) }
        .onDisappear { store.closeCandidates() }
        .barTitle(title)
        .accessibilityIdentifier("members-add-page")
    }

    private func row(_ person: Candidate) -> some View {
        let state = AddState(adding[person.id].flatMap { store.outcome(of: $0) })
        let refusal: String? = switch state {
        case let .refused(words), let .unconfirmed(words): words
        default: nil
        }
        return PeopleRow(face: .person(person.name), name: person.name, said: "@" + person.handle) {
            RowRefusal(words: refusal)
        } offer: {
            switch state {
            case .none, .adding:
                RowButton(PeopleWords.add, busy: state == .adding, saying: PeopleWords.adding) { adding[person.id] = store.add(person.id, to: channel) }
                    .accessibilityLabel((state == .adding ? PeopleWords.adding : PeopleWords.add) + " " + person.name)
            case .added:
                Text("Added").sailText(.small).foregroundStyle(Color(look.textSecondary))
            case .refused:
                // Nothing was done: asked again as a new add.
                RowButton(PeopleWords.tryAgain) {
                    if let client = adding[person.id] { store.discard(client) }
                    adding[person.id] = store.add(person.id, to: channel)
                }
                .accessibilityLabel(PeopleWords.tryAgain + " " + person.name)
            case .unconfirmed:
                // The server may have it: asked again under the same name, which it takes as the same add.
                RowButton(PeopleWords.askAgain) { if let client = adding[person.id] { store.retry(client) } }
                    .accessibilityLabel(PeopleWords.askAgain + " " + person.name)
            }
        }
        .accessibilityElement(children: .contain)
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
