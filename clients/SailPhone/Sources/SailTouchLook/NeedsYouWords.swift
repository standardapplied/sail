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
        Text(Self.said)
            .sailText(.small.weighted(.medium))
            .foregroundStyle(Color(look.accent))
            .lineLimit(1)
            .fixedSize()
    }
}
