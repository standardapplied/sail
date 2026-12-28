import SailDesign
import SwiftUI

/// A page's save in its bar (the Knowledge editor's, an agent's): a filled ink circle with a check, a finger's size; busy, the spinner
/// in place of the check; quiet (dimmed, and not pressable) until there is something to save.
public struct BarSaveDisc: View {
    let busy: Bool
    let ready: Bool
    let words: String
    let busyWords: String
    let action: () -> Void
    @Environment(\.look) private var look

    /// `words` names it ("Save"), `busyWords` while it saves ("Saving").
    public init(busy: Bool, ready: Bool, words: String, busyWords: String, action: @escaping () -> Void) {
        self.busy = busy
        self.ready = ready
        self.words = words
        self.busyWords = busyWords
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color(look.inverse))
                if busy {
                    ProgressView().controlSize(.small).tint(Color(look.onInverse))
                } else {
                    Image(systemName: Symbol.check.rawValue)
                        .sailSymbol(.l, weight: .semibold)
                        .foregroundStyle(Color(look.onInverse))
                }
            }
            .frame(width: Look.Size.bar, height: Look.Size.bar)
            .opacity(ready || busy ? 1 : Look.dim)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(ready && !busy)
        .tip(words)
        .accessibilityAddTraits(ready && !busy ? [] : .isStaticText)
        .accessibilityLabel(busy ? busyWords : words)
    }
}
