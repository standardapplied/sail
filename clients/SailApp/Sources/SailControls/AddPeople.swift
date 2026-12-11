import AppKit
import SailLook

extension Sheet {
    /// Add People: the kit's sheet with no body, one field that filters, `list` under it, Cancel, and Add, the primary.
    public static func addPeople(list: Listed, look: Look, titleFont: TitleFont, mono: LabelFont) -> Sheet {
        let filter = SailTextField(label: nil, placeholder: ChannelWords.filter, look: look, mono: mono)
        return Sheet(title: ChannelWords.addPeople, body: "", field: filter, list: list, confirm: ChannelWords.add, kind: .primary, look: look, titleFont: titleFont)
    }

    /// The sheet as `facts` say: the filter, and what is said in its footer (``say(error:remedy:help:)``); Add on while the person chosen
    /// can be added and in flight while they are; the filter off while nothing can be chosen, and Cancel while an add is under way.
    public func show(_ facts: AddPeopleFacts) {
        guard let field else { return }
        let adding = facts.stage == .adding
        if field.field.stringValue != facts.filter { field.field.stringValue = facts.filter }
        say(error: facts.error, remedy: facts.remedy, help: facts.help)
        field.isEnabled = facts.editable
        cancel.isEnabled = !adding
        confirm.isEnabled = facts.adds || adding
        confirm.fly(adding ? ChannelWords.adding : nil)
        refit()
    }
}
