import SailDesign
import SailSession
import SailTouchLook
import SwiftUI

/// Edit first, for a company agent's post (WIRE.md 4v, K3c): its draft in the composer's own field under the question it answers, to
/// change before it is allowed, and, where the words came back, why, over them. Send gives the words to allow it with (`edited_text`);
/// whoever opened the sheet puts it away, and opens it again with the words where they did not go. Cancel puts it away and nothing
/// is sent. The thread's ask card and the Inbox's row open this one sheet, each from a screen that outlives the row.
public struct EditFirstSheet: View {
    private let question: String
    private let draft: String
    private let why: String?
    private let send: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.look) private var look

    /// `send` is given the words as the composer keeps them (Markdown), never empty; `why` says why they came back, where they did.
    public init(question: String, draft: String, why: String? = nil, send: @escaping (String) -> Void) {
        self.question = question
        self.draft = draft
        self.why = why
        self.send = send
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let why {
                    Text(why)
                        .sailText(.small)
                        .foregroundStyle(Color(look.error))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Look.Space.xl)
                        .padding(.top, Look.Space.m)
                        .accessibilityIdentifier("edit-first-why")
                }
                Spacer(minLength: 0)
                ComposerView(
                    thread: Self.field, facts: ComposerFacts(placeholder: ThreadWords.compactMessage, label: question),
                    drafts: ComposerDrafts(load: { [draft] _ in draft }, save: { _, _ in }), autofocus: true, send: send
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

/// Edit first, open over a thread for the ask on the line `key`: the question it answers and the words it would post.
public struct EditFirst: Identifiable, Equatable {
    public let key: ThreadLine.Key
    public let question: String
    public let draft: String

    public init(key: ThreadLine.Key, question: String, draft: String) {
        self.key = key
        self.question = question
        self.draft = draft
    }

    public var id: ThreadLine.Key {
        key
    }
}
