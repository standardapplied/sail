import SailTouchLook
import SwiftUI

/// What the list says before it has rows: shapes where the rows will be, held back for a moment so a fast answer flashes none.
struct Skeleton: View {
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Bar(width: 120, height: 10).padding(.vertical, Look.Space.m)
            ForEach(0 ..< 4, id: \.self) { _ in
                HStack(alignment: .top, spacing: Look.Space.m) {
                    RoundedRectangle(cornerRadius: Look.Corner.control).fill(Color(look.fillWell)).frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: Look.Space.s) {
                        Bar(width: 160, height: 12)
                        Bar(width: 110, height: 10)
                    }
                }
                .padding(.vertical, Look.Space.m)
            }
            Spacer()
        }
        .padding(.horizontal, Look.Space.l)
        .opacity(shown ? (pulse ? Look.dim : 1) : 0)
        .task {
            try? await Task.sleep(for: .seconds(Look.Timing.skeletonDelay))
            shown = true
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: Look.Timing.pulse).repeatForever(autoreverses: true)) { pulse = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading…")
    }
}

private struct Bar: View {
    let width: Double
    let height: Double
    @Environment(\.look) private var look

    var body: some View {
        RoundedRectangle(cornerRadius: Look.Corner.mark).fill(Color(look.fillWell)).frame(width: width, height: height)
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
                    .foregroundStyle(Color(look.onAccent))
                    .padding(.horizontal, Look.Space.xl)
                    .frame(minHeight: Look.Size.bar)
                    .background(Color(look.accent), in: RoundedRectangle(cornerRadius: Look.Corner.box))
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
