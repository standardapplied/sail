import SailTouchLook
import SwiftUI

/// A link as the welcome draws one: ink words on a `line-3` underline, with a 44 pt target round them; still while `disabled`. The
/// welcome's Change and quiet line, and the launch's Sign out.
struct QuietLink: View {
    let words: String
    var disabled = false
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            Text(words)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .underline(true, color: Color(look.separatorDashed))
                .padding(.horizontal, Look.Space.xs)
                .frame(minWidth: WelcomeMeasure.target, minHeight: WelcomeMeasure.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(disabled)
    }
}
