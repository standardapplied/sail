import SailDesign
import SailTouchLook
import SwiftUI

/// A sheet's title, as "In this thread" and People and agents say theirs: the panel title in the ink, a heading to VoiceOver.
public struct SheetTitle: View {
    let words: String
    @Environment(\.look) private var look

    public init(_ words: String) {
        self.words = words
    }

    public var body: some View {
        Text(words)
            .sailText(.panelTitle)
            .foregroundStyle(Color(look.text))
            .accessibilityAddTraits(.isHeader)
            .padding(.top, Look.Space.l)
    }
}

/// The head of a sheet's section ("Now", "People"): small and strong in the secondary ink, a heading to VoiceOver.
public struct SheetSectionHead: View {
    let words: String
    @Environment(\.look) private var look

    public init(_ words: String) {
        self.words = words
    }

    public var body: some View {
        Text(words)
            .sailText(.small.weighted(.semibold))
            .foregroundStyle(Color(look.textSecondary))
            .padding(.top, Look.Space.l)
            .padding(.bottom, Look.Space.xs)
            .accessibilityAddTraits(.isHeader)
    }
}
