import SailDesign
import SailPanels
import SailTouchEditor
import SailTouchLook
import SwiftUI

/// An agent's instructions (`instructions_md`) in the app's rich Markdown editor, on a full sheet: Cancel and Done in its bar, and, as
/// the words near the server's most, how many there are of how many (said before the limit is hit; past it, Done waits). The editor
/// opens on the words in the person's last choice of rich text or Markdown text, and every change is read back into the sheet's words;
/// its own formatting bar stands over the keyboard, as Knowledge's and a skill's do.
struct AgentInstructionsEditor: View {
    let editor: AgentEditor
    @State private var words = ""
    @State private var opened = false
    @State private var editing: MarkdownEditing?
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if opened, let editing {
                    MarkdownEditorView(editing: editing)
                        .ignoresSafeArea(.keyboard)
                        .opacity(editing.opened ? 1 : 0)
                        .accessibilityLabel(AgentFormWords.instructions)
                } else {
                    Color.clear
                }
                if words.count >= AgentValues.countFrom {
                    Text(AgentFormWords.length(words.count, of: AgentValues.mostInstructions))
                        .sailText(.small)
                        .monospacedDigit()
                        .foregroundStyle(over ? Color(look.error) : Color(look.textSecondary))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, Look.Space.l)
                        .padding(.vertical, Look.Space.xs)
                        .accessibilityIdentifier("agent-instructions-count")
                }
            }
            .background(Color(look.ground).ignoresSafeArea())
            .navigationTitle(AgentFormWords.instructions)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AgentFormWords.done) {
                        editor.values.instructions = words
                        dismiss()
                    }
                    .disabled(over)
                    .accessibilityIdentifier("agent-instructions-done")
                }
            }
        }
        .sheet(item: Binding(get: { editing?.linkAsk }, set: { editing?.linkAsk = $0 })) { ask in
            MarkdownLinkSheet(ask: ask) { address in editing?.link(address, for: ask) }
        }
        .onAppear(perform: open)
        .accessibilityIdentifier("agent-instructions-editor")
    }

    /// The editor, made and opened once on the agent's instructions, the keyboard up; each change and each undo back to a step read
    /// into the sheet's words.
    private func open() {
        guard !opened else { return }
        words = editor.values.instructions
        opened = true
        let made = MarkdownEditing(mode: EditorModeMemory.mode(for: editor.id ?? "new-agent"))
        made.touched = { [weak made] in if let made { words = made.text } }
        made.returned = { (said: String) in words = said }
        editing = made
        let dress = MarkdownDress(look: look, traits: UITraitCollection.current)
        let opening = words
        Task {
            await made.open(opening, dress: dress)
            made.focus()
        }
    }

    private var over: Bool {
        words.count > AgentValues.mostInstructions
    }
}
