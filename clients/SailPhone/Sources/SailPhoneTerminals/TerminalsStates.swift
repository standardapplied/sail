import SailPanels
import SailTouchLook
import SwiftUI

/// What the list says before it has rows (DESIGN-SYSTEM.md section 3.6, Loading): nothing for 150 ms, then a sandbox's head and two
/// terminals as skeleton rows on the list's own measures (Home's lines, as ``SandboxHead`` and ``TerminalRow`` stand), so the rows
/// arrive where their skeleton stood; from 3 s a line saying what it waits on.
struct TerminalsLoading: View {
    /// A sandbox's head and two of its terminals.
    static let reading: [TouchSkeletonRow] = [.sectionHead, .thread, .thread]
    /// The skeleton showed, so the content after it fades in.
    let shown: () -> Void

    var body: some View {
        TouchLoader(rows: Self.reading, waitsOn: PanelWords.waitingForServer, said: PanelWords.loading, shown: shown)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityIdentifier("terminals-loading")
    }
}

/// No sandbox listed (none, or none but those stopped and not kept): what a Cloud terminal is, in a line, and a workspace of the person's own to have one in, where they may; where
/// what they may do could not be read, that.
struct EmptyList: View {
    let creates: Bool
    let unread: String?
    let create: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            LineIconView(icon: .terminal, size: 32).foregroundStyle(Color(look.textTertiary))
            Text("No terminals yet")
                .sailTitle(.title)
                .foregroundStyle(Color(look.text))
            Text("A cloud terminal is a shell in one of your threads’ sandboxes, and it keeps running when you leave.")
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .multilineTextAlignment(.center)
            if creates {
                Button(NewWorkspaceWords.newWorkspace, action: create)
                    .buttonStyle(.dim)
                    .sailText(.labelStrong)
                    .foregroundStyle(Color(look.onInverse))
                    .padding(.horizontal, Look.Space.xl)
                    .frame(minHeight: Look.Size.bar)
                    .background(Color(look.inverse), in: RoundedRectangle(cornerRadius: Look.Corner.box))
                    .padding(.top, Look.Space.s)
                    .accessibilityIdentifier("terminals-empty-new")
            } else {
                Text(unread ?? "A sandbox runs while its thread uses it.")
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
                .buttonStyle(.dim)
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
