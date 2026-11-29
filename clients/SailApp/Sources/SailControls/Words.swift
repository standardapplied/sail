import AppKit

/// The one maker of wrapping labels. AppKit's own wrapping label is selectable, and a selectable
/// label clicked becomes the first responder, takes the keys from what it lies over and hands its
/// words to the field editor, which draws them in the field's own font and colour, without their
/// ink or line height. So words are inert unless they are what a person would paste elsewhere (an
/// error's message, a host, a handle, a key's name, a path, a command): those are `copyable`,
/// selectable with their attributes kept while selected.
@MainActor
public enum Words {
    public static func wrapping(_ words: String = "", copyable: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: words)
        label.isSelectable = copyable
        label.allowsEditingTextAttributes = copyable
        return label
    }
}
