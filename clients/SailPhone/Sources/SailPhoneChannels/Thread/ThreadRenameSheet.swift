import CoreText
import SailChat
import SailDesign
import SailPhoneSession
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI
import UIKit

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
/// finger's height, its words a control's padding in from its edge; its words and its buttons a cluster's gap apart; under the
/// buttons a cluster's gap, the keyboard's own room under the sheet making the rest.
enum RenameMeasure {
    static let side = PeopleMeasure.side
    static let underGrabber = PeopleMeasure.underGrabber
    static let field = Look.Size.bar
    static let fieldPadding = Look.Space.m
    static let gap = Look.Space.m
    static let buttonGap = Look.Space.s
    static let bottom = Look.Space.s

    /// How tall the sheet is before its content is measured, at the Dynamic Type of `traits`, so its first frame stands where the
    /// measured one does: the room under the grabber, the head's line and its room, the field, the buttons a finger's height, and the
    /// gaps and the foot between them.
    static func estimate(traits: UITraitCollection) -> Double {
        let head = TextStyle.small.weighted(.semibold)
        let font = TouchFont.sans(head, size: TouchScale.scaled(head.size, traits: traits))
        let line = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        return underGrabber + Look.Space.l + line.rounded(.up) + Look.Space.xs + gap + field + gap + Look.Size.bar + bottom
    }
}

/// A thread's rename, up over it from the title in its bar (WIRE.md 4zi): under the grabber its head, one field holding the title
/// (empty under its placeholder where the thread is untitled), focused as it shows, the caret at its end; then Cancel, quiet, and
/// Save, the ink primary; the sheet as tall as these, standing over the keyboard. Return saves. What the field holds and what Save
/// does are ``RenameField``'s: until the person types, the field follows the title (the one a rename of theirs on its way asks,
/// else the thread's), and Save of words not typed, or of words that change nothing, sends nothing and the sheet goes. While a
/// rename of the person's is on its way, whichever sheet sent it, Save is busy and the field keeps its words; once the server takes
/// it, the sheet goes, the bar showing the title the answer placed. A refusal is said under the field in the server's words, in the
/// error ink, and the sheet stays with the words kept. Put away while a rename is on its way, the rename goes on: the store holds
/// it (``SessionStore/rename(thread:to:)``), and a sheet opened again shows it on its way.
struct ThreadRenameSheet: View {
    let session: PhoneSession
    let model: ThreadModel
    @State private var field: RenameField
    /// This sheet waits on a rename of the person's: it goes once the store no longer holds it.
    @State private var awaiting = false
    /// The launch's words are saved as it shows, once.
    @State private var saves: Bool
    /// What it holds, measured: the sheet is as tall as that and no taller, standing over the keyboard.
    @State private var height: Double
    @FocusState private var focused: Bool
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    /// `launch` puts words in the field, as the person's, and saves them as it shows; else it follows the title.
    init(session: PhoneSession, model: ThreadModel, launch: String? = nil) {
        self.session = session
        self.model = model
        _field = State(initialValue: launch.map(RenameField.init(typed:)) ?? RenameField(title: model.renameTitle))
        _saves = State(initialValue: launch != nil)
        _height = State(initialValue: RenameMeasure.estimate(traits: UITraitCollection.current))
    }

    var body: some View {
        Watching(session, [.thread, .threads, .connection]) { _ in
            let outcome = model.renaming
            VStack(alignment: .leading, spacing: RenameMeasure.gap) {
                SheetSectionHead(RenameWords.head)
                fieldView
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
            .padding(.bottom, RenameMeasure.bottom)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
            .onChange(of: model.renameTitle) { _, title in field.follow(title) }
            .onChange(of: model.renameSettled(awaiting: awaiting)) { _, settled in if settled { dismiss() } }
        }
        .background(Color(look.surface))
        .onAppear {
            model.showRename()
            awaiting = model.renaming == .underWay
            focused = true
            if saves {
                saves = false
                save()
            }
        }
        .onDisappear { model.letGoRename() }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier("rename-sheet")
    }

    private var fieldView: some View {
        TextField(RenameWords.placeholder, text: Binding(get: { field.words }, set: { field.type($0) }))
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

    /// Save, as the model decides it (``ThreadModel/save(_:)``): the sheet goes, or waits on the words it sent.
    private func save() {
        switch model.save(field) {
        case .close: dismiss()
        case .send: awaiting = true
        case .wait: break
        }
    }

    /// What the sheet says of a rename that failed: the server's words, or why its answer never came.
    static func refusal(_ outcome: CommandOutcome?) -> String? {
        switch outcome {
        case let .refused(words)?, let .unconfirmed(words)?: words
        default: nil
        }
    }
}
