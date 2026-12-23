import SailDesign
import SailTouchLook
import SwiftUI

/// The quiet checks a routine folded, in one calm line centred as a day's name is: "6 quiet checks since Friday" (WIRE.md 4zh, O1).
/// It stands over the divider of the wake that ended them, and at the tail of a desk's conversation for those since its newest loud
/// run. The server says how many and since when, not which, so there is nothing behind it to open.
public struct QuietChecksLine: View {
    private let words: String
    @Environment(\.look) private var look

    public init(_ words: String) {
        self.words = words
    }

    public var body: some View {
        Text(words)
            .sailText(MessageRowMeasure.line)
            .foregroundStyle(Color(look.textTertiary))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("quiet-checks")
    }
}
