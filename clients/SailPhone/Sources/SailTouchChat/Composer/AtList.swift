import SailAPI
import SailDesign
import SailPanels
import SailSession
import SailTouchLook
import SwiftUI

/// The `@` list over the composer, the one gesture for naming someone or something: People and agents first (a person's disc, an
/// agent's mark, "Agent" said quietly after its name), then the things (``ReferenceList``): with nothing typed the thread's own
/// artifacts and a line saying what typing finds; as the person types, Artifacts, Threads, Files and Skills, a few of each, the typed
/// words in each title marked as Search marks them. A group being read stands as skeleton rows of its rows' height; one not read says
/// so in one quiet line and leaves the rest. No line between rows, no box inside the card.
///
/// As tall as what it holds, to ``AtListMeasure/rows`` rows and a half (never past ``AtListMeasure/tallest``), past which it scrolls (the half row says there is more); its
/// height eases as groups arrive or go, at once under Reduce Motion. VoiceOver hears each row as one element, its words then its kind.
struct AtList: View {
    let people: [MentionCandidate]
    let things: ReferenceList
    let row: Double
    let pickMember: (MentionCandidate) -> Void
    let pickThing: (ReferenceOption) -> Void
    let startSandbox: () -> Void
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var tall: Double?
    /// What the list says quietly after an agent's name.
    static let agent = "Agent"

    var body: some View {
        let most = min(row * AtListMeasure.rows, AtListMeasure.tallest)
        ScrollView {
            content
                .onGeometryChange(for: Double.self) { $0.size.height } action: { measured in fit(measured) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(tall ?? most, most))
        .background(Color(look.surfacePop), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .clipShape(RoundedRectangle(cornerRadius: Look.Corner.box))
        .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
        .sailDepth(.raised)
        .accessibilityIdentifier("mention-picker")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !people.isEmpty {
                AtListHead(words: ThreadWords.members, first: true)
                ForEach(people, id: \.id) { member in memberRow(member) }
            }
            ForEach(Array(things.groups.enumerated()), id: \.element.id) { index, group in
                AtListHead(words: ReferenceWords.head(group.kind), first: people.isEmpty && index == 0)
                groupBody(group)
            }
            if things.full {
                quiet(ReferenceWords.full)
            } else if let hint = things.hint {
                quiet(hint)
            } else if people.isEmpty, things.groups.isEmpty, let nothing = things.nothing {
                quiet(nothing).padding(.top, Look.Space.xs)
            }
        }
        .padding(.horizontal, Look.Space.m)
        .padding(.bottom, Look.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A name or a title is one line, and up to three at the accessibility sizes, which wrap rather than cut.
    private var lines: Int {
        typeSize.isAccessibilitySize ? 3 : 1
    }

    private func fit(_ measured: Double) {
        guard tall != nil else { return tall = measured }
        guard abs((tall ?? 0) - measured) > 0.5 else { return }
        withAnimation(TouchMotion.step(reduced: reduced)) { tall = measured }
    }

    private func memberRow(_ member: MentionCandidate) -> some View {
        Button { pickMember(member) } label: {
            HStack(spacing: Look.Space.m) {
                if member.agent { AgentMark(name: member.name, side: AtListMeasure.lead) } else { PersonDisc(name: member.name, side: AtListMeasure.lead) }
                Text(member.name)
                    .sailText(.body)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(lines)
                Spacer(minLength: 0)
                if member.agent { trail(Self.agent) }
            }
            .frame(minHeight: row)
            .contentShape(Rectangle())
        }
        .buttonStyle(.row(.reaching))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(member.agent ? member.name + ", " + Self.agent : member.name)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("mention-" + member.id)
    }

    @ViewBuilder
    private func groupBody(_ group: ReferenceGroup) -> some View {
        switch group.state {
        case let .rows(options):
            ForEach(options) { option in thingRow(option, oneLine: group.kind == .inThread) }
        case let .loading(rows):
            ForEach(0 ..< rows, id: \.self) { index in AtListSkeletonRow(index: index, height: row) }
        case let .failed(words):
            quiet(words)
        case let .startSandbox(starting):
            HStack(spacing: Look.Space.m) {
                Text(ReferenceWords.startSandbox)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: startSandbox) {
                    BusyLabel(ReferenceWords.start, busy: starting, saying: ReferenceWords.starting)
                }
                .buttonStyle(CardButtonStyle(kind: .secondary, look: look))
                .disabled(starting)
                .accessibilityIdentifier("refs-start-sandbox")
            }
            .frame(minHeight: row)
        }
    }

    /// A thing's row: its glyph in the lead's slot, its title with the typed words marked, and under it (or after it, on a row of one
    /// line) its kind and place.
    private func thingRow(_ option: ReferenceOption, oneLine: Bool) -> some View {
        Button { pickThing(option) } label: {
            HStack(spacing: Look.Space.m) {
                Image(systemName: glyph(option).rawValue)
                    .sailSymbol(.l)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: AtListMeasure.lead, height: AtListMeasure.lead)
                VStack(alignment: .leading, spacing: ArtifactRowMeasure.between) {
                    MarkedWords(text: option.title, marks: option.marks, style: .body, ink: look.text, marking: look.text)
                        .lineLimit(lines)
                    if !oneLine, let detail = option.detail {
                        Text(detail)
                            .sailText(.small)
                            .foregroundStyle(Color(look.textTertiary))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let note = oneLine ? option.detail : option.note { trail(note) }
            }
            .frame(minHeight: oneLine ? row : row + Look.Space.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.row(.reaching))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(said(option))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("ref-" + option.id)
    }

    private func glyph(_ option: ReferenceOption) -> Symbol {
        if let kind = option.artifactKind { return ArtifactGlyph.symbol(kind) }
        return ArtifactGlyph.symbol(option.ref.kind)
    }

    private func said(_ option: ReferenceOption) -> String {
        let words: [String?] = [option.title, ReferenceWords.kind(option.ref.kind), option.detail, option.note]
        return words.compactMap(\.self).joined(separator: ", ")
    }

    private func trail(_ words: String) -> some View {
        Text(words)
            .sailText(.small)
            .foregroundStyle(Color(look.textTertiary))
            .lineLimit(1)
            .fixedSize()
    }

    private func quiet(_ words: String) -> some View {
        Text(words)
            .sailText(.small)
            .foregroundStyle(Color(look.textTertiary))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Look.Space.s)
            .padding(.bottom, Look.Space.xs)
    }
}

/// The list's measures: the lead's slot (a disc, a mark or a glyph), how many members it lists, and how many rows it shows before
/// it scrolls.
enum AtListMeasure {
    static let lead = 28.0
    /// How many members the list shows, a few as of each kind of thing: past them, typing finds the rest.
    static let members = 3
    static let rows = 7.5
    /// The most it stands at the largest text sizes, where its rows grow and the room over the keyboard does not.
    static let tallest = 340.0
}

/// A group's head: its words small and quiet, sentence case, more room over it than under, as the design's section heads.
private struct AtListHead: View {
    let words: String
    let first: Bool
    @Environment(\.look) private var look

    var body: some View {
        Text(words)
            .sailText(.small.weighted(.semibold))
            .foregroundStyle(Color(look.textTertiary))
            .padding(.top, first ? Look.Space.m : Look.Space.s)
            .padding(.bottom, Look.Space.xs)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row being read: the lead's square and a bar where the title will stand, at the row's own height, still (the list is brief).
private struct AtListSkeletonRow: View {
    let index: Int
    let height: Double
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.m) {
            RoundedRectangle(cornerRadius: Look.Corner.control)
                .fill(Color(look.fillWellStrong))
                .frame(width: AtListMeasure.lead, height: AtListMeasure.lead)
            RoundedRectangle(cornerRadius: Look.Corner.control)
                .fill(Color(look.fillWellStrong))
                .frame(width: index.isMultiple(of: 2) ? 150 : 110, height: 10)
            Spacer(minLength: 0)
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Words with some of them marked: the style's medium in `ink`, the marked words in its semibold and `marking`, the design's own
/// weights; scaled with Dynamic Type as ``SwiftUI/View/sailText(_:)`` scales its text.
public struct MarkedWords: View {
    let text: String
    let marks: [Range<String.Index>]
    let style: TextStyle<TextFace.Sans>
    let ink: Tint
    let marking: Tint
    @ScaledMetric private var size: Double

    public init(text: String, marks: [Range<String.Index>], style: TextStyle<TextFace.Sans>, ink: Tint, marking: Tint) {
        self.text = text
        self.marks = marks
        self.style = style
        self.ink = ink
        self.marking = marking
        _size = ScaledMetric(wrappedValue: TouchScale.points(style.size), relativeTo: .body)
    }

    public var body: some View {
        var words = AttributedString(text)
        words.font = Font(TouchFont.sans(style, size: size))
        words.foregroundColor = Color(ink)
        let strong = Font(TouchFont.sans(style.weighted(.semibold), size: size))
        for mark in marks {
            guard let range = Range(mark, in: words) else { continue }
            words[range].font = strong
            words[range].foregroundColor = Color(marking)
        }
        return Text(words).kerning(style.tracking * size)
    }
}
