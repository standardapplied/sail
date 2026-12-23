import SailDesign
import SailTouchLook
import SwiftUI

/// Edit first, for a company agent's post (WIRE.md 4v, K3c): its draft in the composer's own field under the question it answers, to
/// change before it is allowed. Send gives the words to allow it with (`edited_text`) and puts the sheet away; Cancel puts it away and
/// nothing is sent. The thread's ask card and the Inbox's row open this one sheet.
public struct EditFirstSheet: View {
    private let question: String
    private let draft: String
    private let send: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.look) private var look

    /// `send` is given the words as the composer keeps them (Markdown), never empty.
    public init(question: String, draft: String, send: @escaping (String) -> Void) {
        self.question = question
        self.draft = draft
        self.send = send
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                ComposerView(
                    thread: Self.field, facts: ComposerFacts(placeholder: ThreadWords.compactMessage, label: question),
                    drafts: ComposerDrafts(load: { [draft] _ in draft }, save: { _, _ in }), autofocus: true,
                    send: { words in
                        send(words)
                        dismiss()
                    }
                )
                .padding(.bottom, Look.Space.s)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(look.surface).ignoresSafeArea())
            .navigationTitle(question)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { SheetClose(ApprovalWords.cancel, id: "edit-first-cancel") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("edit-first")
    }

    /// The composer's name for the field: no thread's, so no thread's draft is read or kept under it.
    private static let field = "edit-first"
}
