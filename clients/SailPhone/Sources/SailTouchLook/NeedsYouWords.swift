import SailDesign
import SwiftUI

/// "Needs you" at a row's end, in flare and medium weight: something in it needs the person. The words say it, never a dot (owner,
/// 27 Dec); VoiceOver reads them with the row.
public struct NeedsYouWords: View {
    /// What it says, once.
    public static let said = "Needs you"
    /// What a row read by VoiceOver says of what it holds unread, where its weight alone shows it.
    public static let unread = "Unread"
    @Environment(\.look) private var look

    public init() {}

    public var body: some View {
        Self.text(look)
            .sailText(.small)
            .lineLimit(1)
            .fixedSize()
    }

    /// The words as text in `look`'s flare and medium weight, to lead a line ``leading(_:then:)`` composes.
    public static func text(_ look: Look) -> Text {
        Text(said).fontWeight(.medium).foregroundStyle(Color(look.accent))
    }

    /// One line led by the words, then " · " and `rest` in the secondary ink, which a row cuts at its end.
    public static func leading(_ look: Look, then rest: String) -> Text {
        let secondary = Color(look.textSecondary)
        return Text("\(text(look))\(Text(" · ").foregroundStyle(secondary))\(Text(rest).foregroundStyle(secondary))")
    }
}
