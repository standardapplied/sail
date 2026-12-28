import SailDesign
import SwiftUI

/// A page's save at its bar's end, the one every form page on the phone has (the Knowledge editor's, a skill's, an agent's, a
/// connector's, an OAuth app's): a filled ink circle with a check, a finger's size; busy, the spinner in place of the check; quiet
/// (dimmed, and not pressable) until there is something to save. Each page names it for a frame by its own `identifier`.
public struct SaveDisc: View {
    public static let save = "Save"
    public static let saving = "Saving"

    let busy: Bool
    let ready: Bool
    let identifier: String
    let action: () -> Void
    @Environment(\.look) private var look

    public init(busy: Bool, ready: Bool, identifier: String, action: @escaping () -> Void) {
        self.busy = busy
        self.ready = ready
        self.identifier = identifier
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
        .tip(Self.save)
        .accessibilityAddTraits(ready && !busy ? [] : .isStaticText)
        .accessibilityLabel(busy ? Self.saving : Self.save)
        .accessibilityIdentifier(identifier)
    }
}
