import SailAPI
import SailDesign
import SailSession
import SailTouchLook
import SwiftUI

/// The glyph of an artifact's kind, one outline family from the design's symbols (``Symbol``): a kind a newer server names is a file.
public enum ArtifactGlyph {
    public static func symbol(_ kind: Artifact.Kind) -> Symbol {
        switch kind {
        case .doc: .docText
        case .sheet: .sheet
        case .slides: .slides
        case .pdf: .pdf
        case .html: .globe
        case .code: .code
        case .image: .image
        case .data: .data
        case .file: .document
        }
    }

    /// The glyph of a reference that names no artifact: a file of the workspace, a thread, a skill.
    public static func symbol(_ kind: Open<MessageRef.Kind>) -> Symbol {
        switch kind {
        case .known(.thread): .hash
        case .known(.skill): .skill
        case .known(.file), .known(.artifact), .unknown: .document
        }
    }
}

/// An artifact's glyph, title and the line under it (kind, size, who published it), as a row of a thread's artifacts and a card in its
/// conversation draw it: the glyph in a slot the width of the design's glyph box, the title one line at its end (three at the
/// accessibility sizes), the line under it quiet. One element to VoiceOver.
public struct ArtifactRowContent: View, Equatable {
    let kind: Artifact.Kind
    let title: Shown
    let detail: String
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var slot = ArtifactRowMeasure.slot

    public init(kind: Artifact.Kind, title: Shown, detail: String) {
        self.kind = kind
        self.title = title
        self.detail = detail
    }

    public init(_ row: ArtifactRow) {
        self.init(kind: row.kind, title: row.title, detail: row.detail)
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.m) {
            Image(systemName: ArtifactGlyph.symbol(kind).rawValue)
                .sailSymbol(.l)
                .foregroundStyle(Color(look.textSecondary))
                .frame(width: slot)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + ArtifactRowMeasure.glyphDrop }
            VStack(alignment: .leading, spacing: ArtifactRowMeasure.between) {
                Text(title.text)
                    .sailText(.body.weighted(.medium))
                    .foregroundStyle(Color(look.text))
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                Text(detail)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title.text), \(detail)")
    }

    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.title == rhs.title && lhs.detail == rhs.detail
    }
}

/// The measures of an artifact's row: the glyph's slot (the design's glyph box at 20 pt), the gap between its title and its line, and
/// how far the glyph's centre stands under the title's baseline to meet the title's middle.
public enum ArtifactRowMeasure {
    public static let slot = StatusGlyph.side + Look.Space.xs
    public static let between = 2.0
    static let glyphDrop = 5.0
}

/// What a message refers to, under its words (WIRE.md section 4zg): each artifact as a card that opens its preview, and the other
/// things (a thread, a file, a skill) as quiet chips, a thread's opening it and the rest only said. Its own view, beside the message's
/// row, so a reference's artifact arriving redraws this alone.
struct RefsBlock: View, Equatable {
    let refs: [ThreadRef]
    let open: @MainActor (ThreadRef.Opens) -> Void
    @ScaledMetric(relativeTo: .body) private var column = MessageRowMeasure.avatar

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            ForEach(Array(refs.enumerated()).filter { $0.element.opens.isArtifact }, id: \.offset) { _, ref in
                ArtifactCard(ref: ref) { open(ref.opens) }
            }
            let chips = refs.filter { !$0.opens.isArtifact }
            if !chips.isEmpty {
                ChipFlow(spacing: Look.Space.s) {
                    ForEach(Array(chips.enumerated()), id: \.offset) { _, ref in RefChip(ref: ref) { open(ref.opens) } }
                }
            }
        }
        .padding(.leading, column + MessageRowMeasure.avatarGap)
        .padding(.top, Look.Space.s)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.refs == rhs.refs
    }
}

/// An artifact a message refers to, as a card in the conversation: its row's content in a well, pressed anywhere to open it.
struct ArtifactCard: View {
    let ref: ThreadRef
    let open: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: open) {
            ArtifactRowContent(kind: ref.artifactKind ?? .file, title: ref.words, detail: detail)
                .padding(.horizontal, Look.Space.m)
                .padding(.vertical, Look.Space.s)
                .frame(minHeight: Look.Size.bar)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
                .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
        }
        .buttonStyle(PressDims())
        .accessibilityHint("Opens the artifact")
        .accessibilityIdentifier("artifact-card")
    }

    /// The held artifact's kind and size; before it is held (or where it is on no page the thread's list read), a neutral word and
    /// glyph, never a kind guessed from the sender's label: the preview reads it by its id.
    private var detail: String {
        guard let artifact = ref.artifact else { return ArtifactWords.artifact }
        return [ArtifactWords.name(of: artifact.kind), ArtifactWords.size(artifact.sizeBytes)].joined(separator: " · ")
    }
}

/// A thread, file or skill a message refers to: its glyph and words in a quiet capsule; a thread's opens it, the others are words alone,
/// as a phone opens no workspace file or skill yet. A finger's height of room round the capsule.
private struct RefChip: View {
    let ref: ThreadRef
    let open: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        let opens = ref.opens != .nothing
        let chip = HStack(spacing: Look.Space.xs) {
            Image(systemName: ArtifactGlyph.symbol(ref.ref.kind).rawValue).sailSymbol(.xs)
            Text(ref.words.text).sailText(.small).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(Color(opens ? look.text : look.textSecondary))
        .padding(.horizontal, Look.Space.s)
        .frame(minHeight: Look.Size.controlSmall)
        .background(Color(look.fillWell), in: Capsule())
        .frame(minHeight: Look.Size.bar)
        .contentShape(Rectangle())
        if opens {
            Button(action: open) { chip }
                .buttonStyle(PressDims())
                .accessibilityHint("Opens the thread")
        } else {
            chip.accessibilityElement(children: .combine)
        }
    }
}

/// A press that dims what it presses, as the system's own plain buttons do.
private struct PressDims: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? Look.dim : 1)
    }
}

/// Chips laid in lines, each line as full as it holds, a gap between them.
private struct ChipFlow: Layout {
    let spacing: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = lines(subviews, width: width)
        let height = rows.map(\.height).reduce(0, +)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for row in lines(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.init(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .init(width: min(size.width, bounds.width), height: size.height))
                x += min(size.width, bounds.width) + spacing
            }
            y += row.height
        }
    }

    private func lines(_ subviews: Subviews, width: Double) -> [(indices: [Int], width: Double, height: Double)] {
        var rows: [(indices: [Int], width: Double, height: Double)] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.init(width: width, height: nil))
            let chip = min(size.width, width)
            if let last = rows.last, last.width + spacing + chip <= width {
                rows[rows.count - 1] = (last.indices + [index], last.width + spacing + chip, max(last.height, size.height))
            } else {
                rows.append(([index], chip, size.height))
            }
        }
        return rows
    }
}

public extension ThreadRef.Opens {
    /// Whether it opens an artifact's preview.
    var isArtifact: Bool {
        if case .artifact = self { true } else { false }
    }
}
