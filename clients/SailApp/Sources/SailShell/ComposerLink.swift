import AppKit
import SailControls
import SailLook

/// Link's sheet (DESIGN-SYSTEM.md section 5, Composer): one field for the address the selected words link to, holding the address
/// of the link they are in where there is one. Its primary takes an address a message may link to (`http`, `https` or `mailto`,
/// ``ComposerField/address(_:)``), `https://` put before a host typed bare and `mailto:` before an email address; anything else is
/// refused under the field, the sheet staying. An empty field on words already linked removes their link.
@MainActor
final class LinkSheet {
    static let add = "Add link", edit = "Edit link", save = "Save link", label = "Address", placeholder = "https://"
    static let help = "A web address or an email address", removes = "Leave it empty to remove the link."
    static let refused = "Sail links to web and email addresses only.", remedy = "Start it with https://, http:// or mailto:"

    let sheet: Sheet
    private let current: URL?
    /// What the person chose, once they did: an address, or none to remove the link.
    private var chosen: URL??

    init(current: URL?, look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.current = current
        let field = SailTextField(label: Self.label, placeholder: Self.placeholder, help: current == nil ? Self.help : Self.removes, look: look, mono: mono)
        field.field.stringValue = current?.absoluteString ?? ""
        sheet = Sheet(title: current == nil ? Self.add : Self.edit, body: "", field: field, confirm: current == nil ? Self.add : Self.save, kind: .primary, look: look, titleFont: titleFont)
    }

    /// The address `typed` names: as typed where a message may link to it, with `mailto:` before an email address typed bare
    /// and `https://` before a host; nil where it is none of them.
    static func address(_ typed: String) -> URL? {
        let word = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = ComposerField.address(word) { return url }
        guard !word.contains(":"), !word.contains("/") || !word.contains("@"), word.contains(".") else { return nil }
        return ComposerField.address((word.contains("@") ? "mailto:" : "https://") + word)
    }

    /// Shown on `window`: `answer` hears the address to link to, or nil to remove the link; nothing where the person cancels.
    func ask(on window: NSWindow, ended: @escaping @MainActor () -> Void, answer: @escaping @MainActor (URL?) -> Void) {
        sheet.hold(on: window, confirmed: { [weak self] in self?.confirmed() }, ended: { [weak self] in
            ended()
            if let chosen = self?.chosen { answer(chosen) }
        })
    }

    private func confirmed() {
        let typed = sheet.field?.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if typed.isEmpty, current != nil {
            chosen = .some(nil)
        } else if let url = Self.address(typed) {
            chosen = .some(url)
        } else {
            sheet.say(error: Self.refused, remedy: Self.remedy, help: nil)
            return sheet.refit()
        }
        sheet.withdraw()
    }
}
