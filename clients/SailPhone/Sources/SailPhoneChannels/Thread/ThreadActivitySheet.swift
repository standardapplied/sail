import SailDesign
import SailPhoneSession
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// "In this thread", over a thread: what is happening in it (``ThreadModel/sheet(for:)``), live while it is up, redrawn by the
/// thread, its sub-threads and the person's channels and not by the conversation. It goes by itself once there is no such thread to
/// say anything of: removed, no longer the person's, or no longer the store's open one.
struct ThreadActivitySheet: View {
    let session: PhoneSession
    let model: ThreadModel
    /// The height it opens at.
    @State private var detent: PresentationDetent
    /// Opens a sub-thread, by its id: the sheet is let go first.
    let open: @MainActor (String) -> Void
    /// Opens the thread's computer's page: the sheet is let go first.
    var computer: @MainActor () -> Void = {}
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    init(session: PhoneSession, model: ThreadModel, large: Bool = false, open: @escaping @MainActor (String) -> Void, computer: @escaping @MainActor () -> Void = {}) {
        self.session = session
        self.model = model
        self.open = open
        self.computer = computer
        _detent = State(initialValue: large ? .large : .medium)
    }

    /// What the sheet's presses do: the model's, and the computer's row opening its page.
    private var actions: ActivitySheetActions {
        var actions = model.sheetActions(open: open)
        actions.computer = computer
        return actions
    }

    var body: some View {
        Watching(session, [.thread, .threads, .children, .me, .people, .connection]) { _ in
            let facts = model.screen().flatMap { model.sheet(for: $0) }
            Group {
                if let facts { ActivitySheetView(facts, actions: actions) } else { Color(look.surface) }
            }
            .onChange(of: facts == nil) { _, gone in if gone { dismiss() } }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
    }
}
