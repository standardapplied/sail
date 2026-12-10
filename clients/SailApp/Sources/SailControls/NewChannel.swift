import AppKit
import SailLook

extension Sheet {
    /// New Channel: the kit's sheet with no body and one field, the name, Cancel, and Create, the primary.
    public static func newChannel(look: Look, titleFont: TitleFont, mono: LabelFont) -> Sheet {
        let name = SailTextField(label: ChannelWords.name, placeholder: "", look: look, mono: mono)
        return Sheet(title: ChannelWords.newChannel, body: "", field: name, confirm: ChannelWords.create, kind: .primary, look: look, titleFont: titleFont)
    }

    /// The sheet as `facts` say: the name and what is said under it, cut to the room the sheet keeps for it and whole on hover; Create
    /// on while the name can be created and in flight while it is; the name off while it cannot be edited, and Cancel while a create
    /// is under way.
    public func show(_ facts: NewChannelFacts) {
        guard let field else { return }
        let creating = facts.stage == .creating
        if field.field.stringValue != facts.name { field.field.stringValue = facts.name }
        field.help = facts.help
        field.remedy = facts.remedy
        field.error = facts.error
        field.tip = nil
        if let whole = facts.error, field.height(forWidth: Self.fieldWidth) > Self.room(of: field) {
            var words = whole.split(separator: " ")
            while words.count > 1, field.height(forWidth: Self.fieldWidth) > Self.room(of: field) {
                words.removeLast()
                field.error = words.joined(separator: " ") + "\u{2026}"
            }
            field.tip = whole
        }
        field.isEnabled = facts.editable
        cancel.isEnabled = !creating
        confirm.isEnabled = facts.creates || creating
        confirm.fly(creating ? ChannelWords.creating : nil)
        refit()
    }
}
