import CoreText
import SailAPI
import SailDesign
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The pile in a channel's or a thread's bar: up to three faces of who is in it, the person first, then the other people, then the
/// agents, and how many are in it, everyone People and agents lists. Made in one pass over what the store holds, so a channel of
/// hundreds of members costs no more than walking them once, and nothing is read for it. Its room in the bar is the same before
/// and after who is in it is known (``waiting(shown:)``), so nothing in the bar moves when the members arrive.
struct PeoplePile: Equatable {
    static let shown = 3

    let faces: [PeopleRoster.Face]
    let count: Int
    /// How many faces its room holds, drawn or not.
    let shown: Int
    /// Who is in it is known; else its room is held with blank faces and no count.
    var known = true

    init(faces: [PeopleRoster.Face], count: Int, shown: Int = Self.shown) {
        self.faces = Array(faces.prefix(shown))
        self.count = count
        self.shown = shown
    }

    /// The pile before who is in it is read: its room, and nothing in it.
    static func waiting(shown: Int = Self.shown) -> Self {
        var pile = Self(faces: [], count: 0, shown: shown)
        pile.known = false
        return pile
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

/// The pile's label in the bar: its faces overlapping, then the count, quiet beside them. The bar's glass is round it; the button that
/// holds it is 44 pt tall.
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

/// How a pile is drawn: its faces a one-line row's tile, each but the first stepping a face less the overlap after the one before, and
/// parted from it by a ring of whatever is behind (the bar's glass, cut out of the face under it), so the overlap reads in light and
/// dark alike; an agent's face the person's soft square, its corner the mark's. The count stands a cluster's gap after the faces.
enum PileMeasure {
    static let side = Look.Size.tileS
    static let overlap = Look.Space.xs
    static let ring = Look.hairline * 1.5
    static let agentCorner = Look.Corner.mark
    static let countGap = Look.Space.s
    static let count = TextStyle<TextFace.Sans>.small.weighted(.medium)

    static var step: Double {
        side - overlap
    }

    /// The width of `shown` faces overlapping.
    static func room(_ shown: Int) -> Double {
        shown > 0 ? side + Double(shown - 1) * step : 0
    }
}

/// A face of the pile, at the pile's side: a person's disc, an agent's soft square with its letters in the mono face. Quieter than the
/// marks of a list's row, which name whom they draw in full: in a pile it is only who is here.
private struct PileFace: View {
    /// nil for a face whose member is not read yet: a blank disc.
    let face: PeopleRoster.Face?
    @Environment(\.look) private var look

    var body: some View {
        let mark = look.avatarInitials, side = PileMeasure.side
        Group {
            switch face {
            case let .person(name)?:
                Text(PersonDisc.initials(name)).font(Font(TouchFont.sans(.labelStrong, size: side * 0.38)))
            case let .agent(name, harness)?:
                Text(Self.letters(ProgramMark.of(harness: harness), name: name)).font(Font(TouchFont.mono(.key.weighted(.semibold), size: side * 0.4)))
            case let .companyAgent(name)?:
                Text(PeopleRoster.initials(of: name)).font(Font(TouchFont.mono(.key.weighted(.semibold), size: side * 0.4)))
            case nil:
                Color.clear
            }
        }
        .foregroundStyle(Color(mark.ink))
        .frame(width: side, height: side)
        .background(Color(mark.fill ?? look.fillWell), in: Self.shape(face))
    }

    /// The outline of `face`: a disc for a person and a blank, a soft square for an agent.
    static func shape(_ face: PeopleRoster.Face?) -> AnyShape {
        switch face {
        case .agent?, .companyAgent?: AnyShape(RoundedRectangle(cornerRadius: PileMeasure.agentCorner))
        case .person?, nil: AnyShape(Circle())
        }
    }

    /// An agent's letters, as its row's mark says them ("Cl", "Cx", "Ag"), by its name where its program has no mark.
    private static func letters(_ mark: ProgramMark, name: String) -> String {
        switch mark.family {
        case .claudeCode: "Cl"
        case .codex: "Cx"
        case .antigravity: "Ag"
        default: String(name.prefix(1)).uppercased() + String(name.dropFirst().prefix(1)).lowercased()
        }
    }
}

/// The ring a face is parted from the one before by: that face's outline, grown by the ring, cut out of this one where they overlap.
private struct Parted: ViewModifier {
    /// The face before this one, nil for the first.
    let before: PeopleRoster.Face??

    func body(content: Content) -> some View {
        if let before {
            let side = PileMeasure.side, grown = side + 2 * PileMeasure.ring
            content.mask {
                Rectangle()
                    .overlay {
                        PileFace.shape(before)
                            .frame(width: grown, height: grown)
                            .position(x: side / 2 - PileMeasure.step, y: side / 2)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
            }
        } else {
            content
        }
    }
}

private struct PileFaces: View {
    let pile: PeoplePile
    let roomy: Bool
    @Environment(\.look) private var look
    /// The count's size as Dynamic Type sets it, for its words' middle to stand at the faces'.
    @ScaledMetric(relativeTo: .body) private var countSize = TouchScale.points(PileMeasure.count.size)

    var body: some View {
        let middle = capHeight / 2
        HStack(spacing: PileMeasure.countGap) {
            // Its room is its full count of faces, fewer drawn in its middle, so nothing moves as its members arrive and a pill of one
            // or two stands even.
            let faces: [PeopleRoster.Face?] = pile.known ? pile.faces.map(Optional.some) : Array(repeating: nil, count: pile.shown)
            ZStack(alignment: .leading) {
                ForEach(Array(faces.enumerated()), id: \.offset) { index, face in
                    PileFace(face: face)
                        .modifier(Parted(before: index == 0 ? nil : .some(faces[index - 1])))
                        .offset(x: Double(index) * PileMeasure.step)
                }
            }
            .frame(width: PileMeasure.room(faces.count), height: PileMeasure.side, alignment: .leading)
            .frame(width: PileMeasure.room(pile.shown))
            // The room of the widest count, "99+", digits of one width, from the first frame: no count, arriving or growing, changes
            // the pill's width. A narrower count stands in its middle, so the room left over is shared by its sides and the pill's
            // padding reads even. Its digits' middle, not its line's, stands at the faces' middle.
            ZStack {
                Text(Self.roomy).hidden()
                Text(pile.known ? PeopleWords.pileCount(pile.count) : "")
                    .foregroundStyle(Color(look.textSecondary))
            }
            .sailText(PileMeasure.count)
            .monospacedDigit()
            .fixedSize()
            .alignmentGuide(VerticalAlignment.center) { line in line[.firstTextBaseline] - middle }
        }
        .padding(.horizontal, roomy ? Look.Space.xs : 0)
        .frame(minHeight: Look.Size.bar)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pile.known ? PeopleWords.pile(pile.count) : PeopleWords.title)
    }

    /// The height of the count's digits, as its face sets them at its size.
    private var capHeight: Double {
        CTFontGetCapHeight(TouchFont.sans(PileMeasure.count, size: countSize))
    }

    private static let roomy = PeopleWords.pileCount(.max)
}
