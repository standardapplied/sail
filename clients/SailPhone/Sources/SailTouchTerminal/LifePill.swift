import SailDesign
import SailSurface
import SailTouchLook
import SwiftUI

/// What a terminal says once its connection gave up: a small glass capsule under the bar that never covers the prompt, saying why
/// and offering "Retry". The whole capsule is the control: pressing it asks again at once.
struct LifePill: View {
    let card: TerminalLife.Card
    let act: (@MainActor () -> Void)?

    @Environment(\.look) private var look

    static let retry = "Retry"

    var body: some View {
        Button {
            act?()
        } label: {
            HStack(alignment: .center, spacing: Look.Space.s) {
                LineIconView(icon: card.tone.icon, size: 16).foregroundStyle(Color(BannerPaint(card.tone, look: look).mark))
                Text(card.said).sailText(.label).lineLimit(2).multilineTextAlignment(.leading)
                if act != nil {
                    Text(Self.retry).sailText(.labelStrong)
                }
            }
            .foregroundStyle(Color(BannerPaint(quiet: look).title))
            .padding(.horizontal, Look.Space.m)
            .frame(minHeight: Self.height)
            .glassEffect(.regular.tint(Color(look.surface)), in: Capsule())
        }
        .buttonStyle(.dim)
        .disabled(act == nil)
        .padding(.horizontal, Look.Space.l)
        .padding(.top, Look.Space.s)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.said)
        .accessibilityHint(act == nil ? "" : card.offer?.title ?? Self.retry)
        .accessibilityIdentifier("terminal-line")
    }

    static let height = Look.Size.controlRegular
}
