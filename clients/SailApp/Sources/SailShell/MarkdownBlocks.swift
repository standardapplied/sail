import AppKit
import SailChat
import SailControls
import SailLook
import SwiftUI

/// Markdown drawn in a SwiftUI page as the conversation draws an agent's words (``BlockStack``): its blocks laid out at the page's
/// width, as tall as they need, each block's words selectable, made again in a new look. Drawn offscreen (the shots' renderer draws no AppKit view), its text
/// stands in the code face.
struct MarkdownBlocks: View {
    let markdown: String
    let look: Look
    let labels: LabelFont?
    @Environment(\.drawsOffscreen) private var offscreen
    @Environment(\.mono) private var mono

    var body: some View {
        if offscreen || labels == nil {
            Text(markdown).font(mono.code).foregroundStyle(Color(look.text)).frame(maxWidth: .infinity, alignment: .leading)
        } else if let labels {
            Blocks(markdown: markdown, ink: ChatInk(look: look, mono: labels))
                .id(Self.inked(look))
        }
    }

    /// What the blocks are inked by: made again when the look changes, as a message's are.
    static func inked(_ look: Look) -> String {
        "\(look.isDark).\(look.increasedContrast)"
    }

    /// The blocks, hosted.
    private struct Blocks: NSViewRepresentable {
        let markdown: String
        let ink: ChatInk

        func makeNSView(context _: Context) -> BlockStack {
            BlockStack(MessageBlocks(markdown).blocks, ink: ink)
        }

        func updateNSView(_ stack: BlockStack, context _: Context) {
            stack.show(MessageBlocks(markdown).blocks)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView stack: BlockStack, context _: Context) -> CGSize? {
            let width: Double = proposal.width.map { Double($0) } ?? PageMeasure.widest
            return CGSize(width: width, height: stack.fit(width))
        }
    }
}
