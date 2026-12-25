import SailDesign
import SwiftUI

/// How the phone moves from one state of a place to the next: a sheet's step giving way to the next, its height with it, a section
/// coming or going; over a fold, snappy, and not at all where the person asked for less motion.
public enum TouchMotion {
    public static func step(reduced: Bool) -> Animation? {
        reduced ? nil : .snappy(duration: Look.Timing.fold)
    }
}

public extension View {
    /// Eases what changes here as `value` changes, as ``TouchMotion/step(reduced:)``: nothing under Reduce Motion.
    func easesSteps(on value: some Equatable) -> some View {
        modifier(EasedSteps(value: value))
    }

    /// A sheet as tall as what it holds and no taller: `first` before it is measured, so its first frame stands about where the
    /// measured one does; the measure taken at once as it shows, then eased to each new height (a refusal said, a step changed), at
    /// once under Reduce Motion.
    func fittedSheet(first: Double) -> some View {
        modifier(FittedSheet(height: first))
    }
}

private struct EasedSteps<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content.animation(TouchMotion.step(reduced: reduced), value: value)
    }
}

private struct FittedSheet: ViewModifier {
    @State var height: Double
    @State private var measured = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: Double.self) { $0.size.height } action: { tall in fit(tall) }
            .presentationDetents([.height(height)])
    }

    private func fit(_ tall: Double) {
        guard measured else {
            measured = true
            height = tall
            return
        }
        withAnimation(TouchMotion.step(reduced: reduced)) { height = tall }
    }
}

/// A button's words with its busy state in place: while what it sent is on its way, a small spinner before the words that say the
/// work ("Saving"), in the ink its button gives it (``CardButtonStyle`` and the row's style tint what they hold). It stands as wide
/// as the wider of its two lines, so the button does not change width as it turns busy and back; one fades into the other. The spinner
/// stands in a control's mark (``ButtonSize/mark``) and turns only while busy. VoiceOver hears the line shown.
public struct BusyLabel: View {
    let words: String
    let busy: Bool
    let busyWords: String

    /// The gap between the spinner and its words.
    public static let spinnerGap = Look.Space.xs

    public init(_ words: String, busy: Bool, saying busyWords: String? = nil) {
        self.words = words
        self.busy = busy
        self.busyWords = busyWords ?? words
    }

    public var body: some View {
        ZStack {
            Text(words).lineLimit(1).fixedSize().opacity(busy ? 0 : 1)
            HStack(spacing: Self.spinnerGap) {
                ZStack { if busy { ProgressView().controlSize(.mini) } }
                    .frame(width: ButtonSize.mark, height: ButtonSize.mark)
                Text(busyWords).lineLimit(1).fixedSize()
            }
            .opacity(busy ? 1 : 0)
        }
        .animation(.linear(duration: Look.Timing.fade), value: busy)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(busy ? busyWords : words)
    }
}
