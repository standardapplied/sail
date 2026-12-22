import SwiftUI

/// The one button that puts a sheet away: the system's close, a round glass xmark at the bar's leading end where iOS 26 puts a sheet's
/// way out (its confirming action, where it has one, takes the trailing end). Bars on the phone carry icons, never words, so the
/// words go to VoiceOver and Voice Control: `words` says what it does ("Close" for a page, "Cancel" for work that is dropped).
public struct SheetClose: ToolbarContent {
    let words: String
    let id: String
    let action: () -> Void

    public init(_ words: String = "Close", id: String = "sheet-close", action: @escaping () -> Void) {
        self.words = words
        self.id = id
        self.action = action
    }

    public var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .close, action: action)
                .tip(words)
                .accessibilityIdentifier(id)
        }
    }
}
