import SailDesign
import SailSurface
import SailTouchLook
import SwiftUI

/// The card over a terminal saying where its connection stands and what to do about it, as the Mac's does (DESIGN-SYSTEM.md section 5,
/// Banner): the banner's paint in a box's corners with its 16 pt mark, its words in `label`; at most one action, the primary. A
/// wait is not a card's to say: the screen says it in a quiet line under its title.
struct LifeCard: View {
    let card: TerminalLife.Card
    let act: (@MainActor () -> Void)?

    @Environment(\.look) private var look

    var body: some View {
        let paint = card.tone == .info ? BannerPaint(quiet: look) : BannerPaint(card.tone, look: look)
        let box = RoundedRectangle(cornerRadius: Look.Corner.box)
        VStack(spacing: Look.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                LineIconView(icon: card.tone.icon, size: 16)
                    .foregroundStyle(Color(paint.mark))
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text(card.said).sailText(.label).multilineTextAlignment(.center).foregroundStyle(Color(paint.title))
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

    /// The offer, the primary: turned over to ink, as the Mac's primary is, at a thumb's height.
    private func button(_ title: String, _ run: @escaping @MainActor () -> Void) -> some View {
        let paint = ButtonPaint(.primary, ButtonState(), look: look)
        return Button(title) { run() }
            .buttonStyle(.dim)
            .sailText(.labelStrong)
            .foregroundStyle(Color(paint.label))
            .padding(.horizontal, Look.Space.xl)
            .frame(minHeight: Look.Size.bar)
            .background(paint.fill.map { Color($0) } ?? Color.clear, in: RoundedRectangle(cornerRadius: Look.Corner.control))
            .accessibilityIdentifier("terminal-retry")
    }
}
