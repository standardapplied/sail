import SailChat
import SailDesign
import SailPhoneSession
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The words of a thread's rename.
enum RenameWords {
    static let head = "Rename thread"
    static let placeholder = "Thread title"
    static let save = "Save"
    static let saving = "Saving"
    static let cancel = "Cancel"
    /// The title in the bar, to VoiceOver, where it offers the rename.
    static func label(_ title: String) -> String {
        "Rename thread, " + title
    }

    static let hint = "Opens its title to edit"
}

/// The sizes of the rename's sheet: the sheet's sides and its room under the grabber, as People and agents has them; the field a
/// finger's height, its words a control's padding in from its edge; its words and its buttons a cluster's gap apart.
enum RenameMeasure {
    static let side = PeopleMeasure.side
    static let underGrabber = PeopleMeasure.underGrabber
    static let field = Look.Size.bar
    static let fieldPadding = Look.Space.m
    static let gap = Look.Space.m
    static let buttonGap = Look.Space.s
}

/// A thread's rename, up over it from the title in its bar (WIRE.md 4zi): under the grabber its head, one field holding the title
/// (empty under its placeholder where the thread is untitled), the sheet as tall as these and standing over the keyboard, focused as it shows, the caret at its end; then Cancel, quiet, and
/// Save, the ink primary. Return saves. Save sends the words, a blank title as none; while they are on their way Save is busy and the
/// field keeps them; taken, the sheet goes, the bar showing the title the answer placed. A refusal is said under the field in the
/// server's words, in the error ink, and the sheet stays with the words kept. Save of the title the thread holds sends nothing and
/// the sheet goes. What the rename stands at is the store's (``SessionStore/rename(thread:to:)``): the sheet holds only its words.
struct ThreadRenameSheet: View {
    let session: PhoneSession
    let model: ThreadModel
    @State private var words: String
    /// The words were sent from this sheet: it goes once the store no longer holds their rename, which the server took.
    @State private var sent = false
    /// The launch's words are saved as it shows, once.
    @State private var saves: Bool
    /// What it holds, measured: the sheet is as tall as that and no taller, standing over the keyboard.
    @State private var height: Double?
    @FocusState private var focused: Bool
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    /// `launch` puts words in the field and saves them as it shows; else it holds the thread's title.
    init(session: PhoneSession, model: ThreadModel, launch: String? = nil) {
        self.session = session
        self.model = model
        _words = State(initialValue: launch ?? model.title)
        _saves = State(initialValue: launch != nil)
    }

    var body: some View {
        Watching(session, [.thread, .threads, .connection]) { _ in
            let outcome = model.renaming
            VStack(alignment: .leading, spacing: RenameMeasure.gap) {
                SheetSectionHead(RenameWords.head)
                field
                if let refusal = Self.refusal(outcome) {
                    Text(refusal)
                        .sailText(.small)
                        .foregroundStyle(Color(look.error))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("rename-refusal")
                }
                buttons(busy: outcome == .underWay)
            }
            .padding(.horizontal, RenameMeasure.side)
            .padding(.top, RenameMeasure.underGrabber)
            .padding(.bottom, RenameMeasure.side)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
            .onChange(of: outcome == nil) { _, settled in if settled, sent { dismiss() } }
        }
        .background(Color(look.surface))
        .onAppear {
            model.showRename()
            focused = true
            if saves {
                saves = false
                save()
            }
        }
        .onDisappear { model.letGoRename() }
        .presentationDetents(height.map { [.height($0)] } ?? [.medium])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier("rename-sheet")
    }

    private var field: some View {
        TextField(RenameWords.placeholder, text: $words)
            .sailText(.body)
            .foregroundStyle(Color(look.text))
            .focused($focused)
            .submitLabel(.done)
            .onSubmit(save)
            .padding(.horizontal, RenameMeasure.fieldPadding)
            .frame(minHeight: RenameMeasure.field)
            .background(Color(look.field), in: RoundedRectangle(cornerRadius: Look.Corner.control))
            .overlay(RoundedRectangle(cornerRadius: Look.Corner.control).strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline))
            .accessibilityLabel(RenameWords.placeholder)
            .accessibilityIdentifier("rename-field")
    }

    private func buttons(busy: Bool) -> some View {
        HStack(spacing: RenameMeasure.buttonGap) {
            Spacer(minLength: 0)
            Button(RenameWords.cancel) { dismiss() }
                .buttonStyle(CardButtonStyle(kind: .quiet, look: look))
                .accessibilityIdentifier("rename-cancel")
            Button(action: save) {
                HStack(spacing: RowButtonMeasure.spinnerGap) {
                    if busy { ProgressView().controlSize(.mini).tint(Color(look.onInverse)) }
                    Text(busy ? RenameWords.saving : RenameWords.save).lineLimit(1).fixedSize()
                }
            }
            .buttonStyle(CardButtonStyle(kind: .inkPrimary, look: look))
            .accessibilityIdentifier("rename-save")
        }
    }

    /// Sends the words, unless a rename of them is on its way; words that would not change the title send nothing, and the sheet goes.
    private func save() {
        guard model.renaming != .underWay else { return }
        guard model.renames(to: words) else { return dismiss() }
        if model.rename(to: words) { sent = true }
    }

    /// What the sheet says of a rename that failed: the server's words, or why its answer never came.
    static func refusal(_ outcome: CommandOutcome?) -> String? {
        switch outcome {
        case let .refused(words)?, let .unconfirmed(words)?: words
        default: nil
        }
    }
}
