import SailAPI
import SailDesign
import SailTouchChat
import SailTouchLook
import SwiftUI

/// How many are in a channel or a thread, as its bar says it beside the people glyph: everyone People and agents lists (the people and
/// the agents that have not left, of a kind this app knows), counted in one pass over what the store holds, so a channel of hundreds
/// of members costs no more than walking them once, and nothing is read for it; nil until they are read.
struct PeopleCount: Equatable {
    let count: Int?

    /// Before who is in it is read: nothing counted, its digit's room held.
    static let waiting = PeopleCount(count: nil)

    init(count: Int?) {
        self.count = count
    }

    /// A channel's: its members that have not left, of a kind this app knows.
    init(channel members: [Member]) {
        count = members.reduce(0) { (sum: Int, member: Member) -> Int in
            guard !member.left, case .known = member.kind else { return sum }
            return sum + 1
        }
    }

    /// A thread's: everyone People and agents lists of it.
    init(thread: ThreadMembers) {
        count = thread.count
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

/// The bar's people control (owner, 27 Dec: one icon's width, never a pile of faces): the people glyph and, beside it, how many are in
/// the channel or thread in small strong words, in the same glass group as the bar's other glyphs. Its digit's room is held until
/// the count is read, so nothing moves when it comes. 44 pt tall; one element to VoiceOver, "People and agents, 5".
struct PeopleCountLabel: View, Equatable {
    let people: PeopleCount

    var body: some View {
        // A bar's item is drawn apart from the page: it takes the look of the appearance itself.
        PeopleCountWords(people: people).sailLook()
    }

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.people == other.people
    }
}

/// The count's style and its room from the glyph.
enum PeopleCountMeasure {
    static let style = TextStyle<TextFace.Sans>.small.weighted(.semibold)
    static let gap = Look.Space.xs
}

private struct PeopleCountWords: View {
    let people: PeopleCount
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: PeopleCountMeasure.gap) {
            BarSymbol.people.image
            ZStack {
                if let count = people.count {
                    Text(PeopleWords.pileCount(count))
                } else {
                    Text(PeopleWords.pileCount(1)).hidden()
                }
            }
            .sailText(PeopleCountMeasure.style)
            .monospacedDigit()
            .fixedSize()
        }
        .foregroundStyle(Color(look.text))
        .frame(minHeight: Look.Size.bar)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(people.count.map(PeopleWords.pile) ?? PeopleWords.title)
    }
}
