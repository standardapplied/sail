import SailTouchLook
import SwiftUI

/// The rich Markdown editor, for words that are not a knowledge file (a company agent's instructions): opened on `words` in the
/// person's last choice of rich text or Markdown text, each change told (`changed`, with the words) so the page that holds them keeps
/// them; the editor's own formatting bar over the keyboard, as the knowledge editor has it.
public struct MarkdownWordsEditor: View {
    let words: String
    let person: String
    let label: String
    let changed: (String) -> Void
    @State private var editing: MarkdownEditing?
    @Environment(\.look) private var look

    public init(words: String, person: String, label: String, changed: @escaping (String) -> Void) {
        self.words = words
        self.person = person
        self.label = label
        self.changed = changed
    }

    public var body: some View {
        Group {
            if let editing {
                MarkdownEditorView(editing: editing)
                    .ignoresSafeArea(.keyboard)
                    .opacity(editing.opened ? 1 : 0)
                    .accessibilityLabel(label)
            } else {
                Color.clear
            }
        }
        .sheet(item: Binding(get: { editing?.linkAsk }, set: { editing?.linkAsk = $0 })) { ask in
            MarkdownLinkSheet(ask: ask) { address in editing?.link(address, for: ask) }
        }
        .task { if editing == nil { await open() } }
    }

    private func open() async {
        let made = MarkdownEditing(mode: EditorModeMemory.mode(for: person))
        made.touched = { [changed, made] in changed(made.text) }
        made.returned = { [changed] words in changed(words) }
        editing = made
        await made.open(words, dress: MarkdownDress(look: look, traits: UITraitCollection.current))
        made.view.becomeFirstResponder()
    }
}
