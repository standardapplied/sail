import SailDesign
import SailSurface
import SailTouchLook
import SwiftUI

/// The card over a terminal saying where its connection stands and what to do about it, as the Mac's does (DESIGN-SYSTEM.md section 5,
/// Banner, and section 3.3, Reconnecting): the banner's paint in a box's corners with its 16 pt mark, its words in `label`; a wait
/// is said with three typed dots after the words in the mark's place, never a spinner; at most one action, the primary.
struct LifeCard: View {
    let card: TerminalLife.Card
    let act: (@MainActor () -> Void)?

    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var began = Date()

    var body: some View {
        let paint = card.tone == .info ? BannerPaint(quiet: look) : BannerPaint(card.tone, look: look)
        let box = RoundedRectangle(cornerRadius: Look.Corner.box)
        VStack(spacing: Look.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                if !card.typing {
                    LineIconView(icon: card.tone.icon, size: 16)
                        .foregroundStyle(Color(paint.mark))
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                }
                words.foregroundStyle(Color(paint.title))
            }
            if let offer = card.offer, let act {
                button(offer.title, act)
            }
        }
        .padding(Look.Space.m + Look.hairline)
        .background(box.fill(Color(paint.fill)))
        .overlay(box.strokeBorder(Color(paint.edge), lineWidth: Look.hairline))
        .padding(.horizontal, Look.Space.l)
        .frame(maxWidth: Self.widest)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(card.said)
        .accessibilityIdentifier("terminal-line")
    }

    /// At most as wide as the Mac's card.
    static let widest = 420.0

    /// The words, with the dots of a wait typed after them where it is one: each drawn, shown while typed, so the words never move.
    @ViewBuilder private var words: some View {
        if card.typing {
            TimelineView(.periodic(from: began, by: Look.Timing.stagger)) { context in
                let typed = reduceMotion ? TypedDots.count : TypedDots.typed(at: context.date.timeIntervalSince(began))
                HStack(spacing: 0) {
                    Text(card.said)
                    ForEach(0 ..< TypedDots.count, id: \.self) { dot in Text(".").opacity(typed > dot ? 1 : 0) }
                }
                .sailText(.label)
            }
        } else {
            Text(card.said).sailText(.label).multilineTextAlignment(.center)
        }
    }

    /// The offer, the primary: turned over to ink, as the Mac's primary is, at a thumb's height.
    private func button(_ title: String, _ run: @escaping @MainActor () -> Void) -> some View {
        let paint = ButtonPaint(.primary, ButtonState(), look: look)
        return Button(title) { run() }
            .sailText(.labelStrong)
            .foregroundStyle(Color(paint.label))
            .padding(.horizontal, Look.Space.xl)
            .frame(minHeight: Look.Size.bar)
            .background(paint.fill.map { Color($0) } ?? Color.clear, in: RoundedRectangle(cornerRadius: Look.Corner.control))
            .accessibilityIdentifier("terminal-retry")
    }
}
