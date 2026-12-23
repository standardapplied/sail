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
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    init(session: PhoneSession, model: ThreadModel, large: Bool = false, open: @escaping @MainActor (String) -> Void) {
        self.session = session
        self.model = model
        self.open = open
        _detent = State(initialValue: large ? .large : .medium)
    }

    var body: some View {
        Watching(session, [.thread, .threads, .children, .me, .people, .connection]) { _ in
            let facts = model.screen().flatMap { model.sheet(for: $0) }
            Group {
                if let facts { ActivitySheetView(facts, actions: model.sheetActions(open: open)) } else { Color(look.surface) }
            }
            .onChange(of: facts == nil) { _, gone in if gone { dismiss() } }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
    }
}
