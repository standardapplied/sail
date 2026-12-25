import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// Run now, asked first: a run by hand may cost and it writes where its agent writes, so the sheet says both in one line under the
/// question, then Cancel, quiet, and Run now, the primary. As tall as what it holds. Run now sends the run and puts the sheet away;
/// the page under it says the run is on its way, and the server's refusal where it refuses.
struct RunNowSheet: View {
    let name: String
    let said: String
    let run: () -> Void
    @State private var height = Look.Size.bar * 5
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(AgentWords.runNowAsk(name))
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
            Text(said)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Look.Space.s) {
                Button("Cancel") { dismiss() }
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look))
                    .accessibilityIdentifier("run-now-cancel")
                Button {
                    run()
                    dismiss()
                } label: {
                    Text(AgentWords.runNow).frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .accessibilityIdentifier("run-now-confirm")
            }
            .padding(.top, Look.Space.xs)
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier("run-now-sheet")
    }
}
