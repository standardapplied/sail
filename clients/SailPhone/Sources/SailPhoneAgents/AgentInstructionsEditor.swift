import SailDesign
import SailPanels
import SailPhoneKnowledge
import SailTouchLook
import SwiftUI

/// An agent's instructions (`instructions_md`) in the app's rich Markdown editor, on a full sheet: Cancel and Done in its bar, and, as
/// the words near the server's most, how many there are of how many (said before the limit is hit; past it, Done waits). The one place
/// this target reaches the editor, so moving the editor to a shared target is this file's import alone.
struct AgentInstructionsEditor: View {
    let editor: AgentEditor
    @State private var words = ""
    @State private var opened = false
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if opened {
                    MarkdownWordsEditor(words: words, person: editor.id ?? "new-agent", label: AgentFormWords.instructions) { words = $0 }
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
        .onAppear {
            guard !opened else { return }
            words = editor.values.instructions
            opened = true
        }
        .accessibilityIdentifier("agent-instructions-editor")
    }

    private var over: Bool {
        words.count > AgentValues.mostInstructions
    }
}
