import SailPanels
import SailTouchLook
import SwiftUI

/// What the list says before it has rows, as the Mac's Terminals panel says it (DESIGN-SYSTEM.md section 3.6, Loading): nothing for 150 ms,
/// then a computer's head and two sessions as skeleton rows, and from 3 s a line saying what it waits on.
struct TerminalsLoading: View {
    /// A computer's sub-head and two sessions one level in, the Cloud being read.
    static let reading: [SkeletonRow] = [.subHead, .list(level: 1, glyph: true), .list(level: 1, glyph: true)]
    /// The skeleton showed, so the content after it fades in.
    let shown: () -> Void

    var body: some View {
        TouchLoader(Self.reading, waitsOn: PanelWords.waitingForServer, said: PanelWords.loading, shown: shown)
            .padding(.horizontal, Look.Space.l)
            .padding(.top, Look.Space.s)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityIdentifier("terminals-loading")
    }
}

/// No terminal runs: what a Cloud terminal is, in a line, and a way to start one where a computer runs.
struct EmptyList: View {
    let canStart: Bool
    let start: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            LineIconView(icon: .terminal, size: 32).foregroundStyle(Color(look.textTertiary))
            Text("No terminals yet")
                .sailTitle(.title)
                .foregroundStyle(Color(look.text))
            Text("A cloud terminal is a shell on one of your company’s computers, and it keeps running when you leave.")
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .multilineTextAlignment(.center)
            if canStart {
                Button("New terminal", action: start)
                    .sailText(.labelStrong)
                    .foregroundStyle(Color(look.onInverse))
                    .padding(.horizontal, Look.Space.xl)
                    .frame(minHeight: Look.Size.bar)
                    .background(Color(look.inverse), in: RoundedRectangle(cornerRadius: Look.Corner.box))
                    .padding(.top, Look.Space.s)
                    .accessibilityIdentifier("terminals-empty-new")
            } else {
                Text("A computer runs while one of your threads uses it.")
                    .sailText(.small)
                    .foregroundStyle(Color(look.textTertiary))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: Look.readableWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("terminals-empty")
    }
}

/// The list could not be read: why, and a way to ask again.
struct FailedList: View {
    let why: String
    let again: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            LineIconView(icon: .cloudOff, size: 32).foregroundStyle(Color(look.textTertiary))
            Text("Can’t list your terminals")
                .sailTitle(.title)
                .foregroundStyle(Color(look.text))
            Text(why)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .multilineTextAlignment(.center)
            Button("Try again", action: again)
                .sailText(.labelStrong)
                .foregroundStyle(Color(look.text))
                .padding(.horizontal, Look.Space.xl)
                .frame(minHeight: Look.Size.bar)
                .background(Color(look.field), in: RoundedRectangle(cornerRadius: Look.Corner.box))
                .accessibilityIdentifier("terminals-retry")
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: Look.readableWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("terminals-failed")
    }
}
