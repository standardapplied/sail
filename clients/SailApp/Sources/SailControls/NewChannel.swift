import AppKit
import SailLook

extension Sheet {
    /// New Channel: the kit's sheet with no body and one field, the name, Cancel, and Create, the primary.
    public static func newChannel(look: Look, titleFont: TitleFont, mono: LabelFont) -> Sheet {
        let name = SailTextField(label: ChannelWords.name, placeholder: "", look: look, mono: mono)
        return Sheet(title: ChannelWords.newChannel, body: "", field: name, confirm: ChannelWords.create, kind: .primary, look: look, titleFont: titleFont)
    }

    /// The sheet as `facts` say: the name and what is said under it (``say(error:remedy:help:)``); Create on while the name can be
    /// created and in flight while it is; the name off while it cannot be edited, and Cancel while a create is under way.
    public func show(_ facts: NewChannelFacts) {
        guard let field else { return }
        let creating = facts.stage == .creating
        if field.field.stringValue != facts.name { field.field.stringValue = facts.name }
        say(error: facts.error, remedy: facts.remedy, help: facts.help)
        field.isEnabled = facts.editable
        cancel.isEnabled = !creating
        confirm.isEnabled = facts.creates || creating
        confirm.fly(creating ? ChannelWords.creating : nil)
        refit()
    }
}
