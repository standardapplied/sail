import SailSession
import SailTouchLook
import SwiftUI

/// The end of a conversation while an agent's turn is open: its words so far as `row` draws a line, or, with nothing said yet, the
/// agent `working` names; no row at all otherwise. The words are read here and not by the conversation, so each frame of them draws
/// this row alone.
struct SpeakingRow<Row: View>: View {
    let speaking: @MainActor () -> ThreadLine?
    let working: String?
    let row: (ThreadLine) -> Row

    var body: some View {
        if let line = speaking() {
            row(line)
        } else if let working {
            WorkingRow(name: working)
                .rowStyle(top: ConversationMeasure.gap)
        }
    }
}

/// Nothing to see: tells `changed` each time the agent's words do, and as they come and go.
struct SpeakingFollower: View {
    let speaking: @MainActor () -> ThreadLine?
    let changed: () -> Void

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: speaking()) { _, _ in changed() }
    }
}
