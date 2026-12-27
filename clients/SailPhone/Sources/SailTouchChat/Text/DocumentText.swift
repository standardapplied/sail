import SailChat
import SailDesign
import SailTouchLook
import SwiftUI

/// One block of a Markdown document (a knowledge file), drawn on its own so a long document is a lazy stack of blocks: a heading at
/// the document's scale (the first level in the title's serif, the second as a panel's title, the rest in the body's weight of a title),
/// with room above it unless it opens the document; any other block as a message draws it. Messages keep their own headings
/// (``BlockView/heading``): this is the document's look, apart.
public struct DocumentBlockView: View, Equatable {
    private let block: MessageBlocks.Block
    private let first: Bool

    /// `block`, `first` where it opens the document.
    public init(_ block: MessageBlocks.Block, first: Bool) {
        self.block = block
        self.first = first
    }

    public var body: some View {
        switch block {
        case let .heading(level, text): DocumentHeading(level: level, text: text).padding(.top, first ? 0 : DocumentMeasure.above(level))
        default: BlockView(block: block, names: [:], depth: 0).equatable()
        }
    }
}

/// A heading of a document: the first level in the serif's page title, the second in the panel title's face, the rest in the body's
/// face at a title's weight; a header to VoiceOver.
private struct DocumentHeading: View {
    let level: Int
    let text: String
    @Environment(\.look) private var look

    var body: some View {
        Group {
            switch level {
            case 1: Text(Self.plain(text)).sailTitle(.pageTitle)
            case 2: Paragraph(text: text, names: [:], style: .panelTitle)
            default: Paragraph(text: text, names: [:], style: BlockView.heading)
            }
        }
        .foregroundStyle(Color(look.text))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }

    /// The heading's words without their inline marks, as the serif draws them plain.
    static func plain(_ text: String) -> String {
        MessageInline.runs(text, names: [:]).map(\.text).joined()
    }
}

/// The room above a document's heading: more over a greater heading.
enum DocumentMeasure {
    static func above(_ level: Int) -> Double {
        level <= 2 ? Look.Space.l : Look.Space.s
    }
}
