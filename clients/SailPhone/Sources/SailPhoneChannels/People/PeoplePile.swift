import SailAPI
import SailDesign
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The pile in a channel's or a thread's bar: up to three faces of who is in it, the person first, then the other people, then the
/// agents, and how many are in it, everyone People and agents lists. Made in one pass over what the store holds, so a channel of
/// hundreds of members costs no more than walking them once, and nothing is read for it.
struct PeoplePile: Equatable {
    static let shown = 3

    let faces: [PeopleRoster.Face]
    let count: Int

    init(faces: [PeopleRoster.Face], count: Int, shown: Int = Self.shown) {
        self.faces = Array(faces.prefix(shown))
        self.count = count
    }

    /// A channel's: its members that have not left, of a kind this app knows.
    init(channel members: [Member], me: String?) {
        var you: [PeopleRoster.Face] = [], others: [PeopleRoster.Face] = [], agents: [PeopleRoster.Face] = []
        var count = 0
        for member in members where !member.left {
            switch member.kind {
            case .known(.person):
                count += 1
                if member.id == me { you = [.person(member.name)] } else if others.count < Self.shown { others.append(.person(member.name)) }
            case .known(.agent):
                count += 1
                if agents.count < Self.shown { agents.append(.agent(member.name, harness: member.harness?.rawValue ?? member.id)) }
            case .known(.companyAgent):
                count += 1
                if agents.count < Self.shown { agents.append(.companyAgent(member.name)) }
            case .unknown:
                break
            }
        }
        self.init(faces: you + others + agents, count: count)
    }

    /// A thread's: the person, then its agents, each agent's face as the channel's members say it, then the other people; two faces
    /// at most, so the thread's title keeps its room beside the pile and More.
    init(thread: ThreadMembers, members: [Member], shown: Int = 2) {
        let you = thread.people.filter(\.you).map { PeopleRoster.Face.person($0.name) }
        let others = thread.people.filter { !$0.you }.prefix(shown).map { PeopleRoster.Face.person($0.name) }
        let agents = thread.agents.prefix(shown).map { agent -> PeopleRoster.Face in
            let member = members.first { $0.id == agent.id }
            return member?.kind == .known(.companyAgent) ? .companyAgent(agent.name) : .agent(agent.name, harness: member?.harness?.rawValue ?? agent.id)
        }
        self.init(faces: you + agents + others, count: thread.count, shown: shown)
    }
}

/// A face of a member, at `side`: a person's disc, a harness agent's square with its program's letters, a company agent's with its
/// name's initials.
struct PeopleFaceView: View {
    let face: PeopleRoster.Face
    let side: Double

    var body: some View {
        switch face {
        case let .person(name): PersonDisc(name: name, side: side)
        case let .agent(name, harness):
            let mark = ProgramMark.of(harness: harness)
            if mark == .shell { AgentMark(name: name, side: side) } else { AgentMark(mark: mark, side: side) }
        case let .companyAgent(name): AgentMark(letters: PeopleRoster.initials(of: name), side: side)
        }
    }
}

/// The pile's label in the bar: its faces side by side, then the count. The bar's
/// glass is round it; the button that holds it is 44 pt tall.
struct PeoplePileLabel: View, Equatable {
    let pile: PeoplePile
    /// Room is kept at its sides: it stands alone in its glass, not beside More in a thread's.
    var roomy = true

    var body: some View {
        // A bar's item is drawn apart from the page: it takes the look of the appearance itself.
        PileFaces(pile: pile, roomy: roomy).sailLook()
    }

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.pile == other.pile && one.roomy == other.roomy
    }
}

private struct PileFaces: View {
    let pile: PeoplePile
    let roomy: Bool
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.s) {
            // Touching, not stacked: the bar's glass draws what it holds in its own vibrant ink, so a ring filled in the page's
            // ink would show as a blot in the dark.
            HStack(spacing: -Look.hairline) {
                ForEach(Array(pile.faces.enumerated()), id: \.offset) { _, face in
                    PeopleFaceView(face: face, side: Look.Size.tileS)
                }
            }
            Text(String(pile.count))
                .sailText(.labelStrong)
                .foregroundStyle(Color(look.textSecondary))
                .monospacedDigit()
        }
        .padding(.horizontal, roomy ? Look.Space.xs : 0)
        .frame(minHeight: Look.Size.bar)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PeopleWords.pile(pile.count))
    }
}
