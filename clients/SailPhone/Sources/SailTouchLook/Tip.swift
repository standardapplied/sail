import SwiftUI

public extension View {
    /// Says what an icon-only control is, as the Mac's `.tip` does on hover: on the phone words are what VoiceOver and Voice Control read,
    /// and the system's own `.help` is not used, so one call carries the control's name.
    func tip(_ words: String) -> some View {
        accessibilityLabel(words)
    }
}
