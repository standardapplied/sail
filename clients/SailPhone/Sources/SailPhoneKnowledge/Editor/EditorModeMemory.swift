import Foundation

/// Which way a person last chose to edit Markdown on this device, rich text or Markdown text: kept per person, so another person
/// signed in here keeps their own; rich text until a choice is made.
enum EditorModeMemory {
    static func key(_ person: String) -> String {
        "knowledge.editor.mode." + person
    }

    static func mode(for person: String, in defaults: UserDefaults = .standard) -> MarkdownMode {
        defaults.string(forKey: key(person)).flatMap(MarkdownMode.init(rawValue:)) ?? .rich
    }

    static func remember(_ mode: MarkdownMode, for person: String, in defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: key(person))
    }
}
