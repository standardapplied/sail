import AppKit
import SailControls
import SailLook

/// New Channel, the kit's sheet with its one field, at its real size: empty, a name typed, one that breaks the rule with the name
/// that would keep it, being created, refused in the server's words, not known whether it was made, signed out, too long, a long
/// refusal cut to its room, a long name, right to left.
@MainActor
extension GalleryEntry {
    static let newChannel = GalleryEntry(name: "new-channel", title: "New Channel", columns: 2, specimens: newChannels)
    static let longRefusal = "Channel name 'app' is already taken by a channel you cannot see; ask whoever made it to add you to it, or choose another name for yours, which no other channel on this server holds yet."

    static func newChannels(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titleFont = try? TitleFont(directory: Gallery.fonts) else { return [] }
        func sheet(_ label: String, _ facts: NewChannelFacts, keys: Bool = true, rightToLeft: Bool = false) -> Specimen {
            let sheet = Sheet.newChannel(look: look, titleFont: titleFont, mono: mono)
            sheet.show(facts)
            let content = sheet.laidOut()
            return Specimen(label: label, view: content, size: content.frame.size, rightToLeft: rightToLeft) { window in
                guard keys, let field = sheet.field?.field, field.isEnabled else { return }
                window.makeFirstResponder(field)
                field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.count, length: 0)
            }
        }
        return [
            sheet("empty", NewChannelFacts(name: "")),
            sheet("typing", NewChannelFacts(name: "design")),
            sheet("breaks the rule", NewChannelFacts(name: "Design Team")),
            sheet("starts with a dash", NewChannelFacts(name: "-design")),
            sheet("creating", NewChannelFacts(name: "design", stage: .creating)),
            sheet("refused", NewChannelFacts(name: "app", stage: .refused("Channel name 'app' is already taken."))),
            sheet("not known whether it was made", NewChannelFacts(name: "design", stage: .unconfirmed), keys: false),
            sheet("signed out", NewChannelFacts(name: "design", closed: "Signed out"), keys: false),
            sheet("too long", NewChannelFacts(name: String(repeating: "design-", count: 10))),
            sheet("a long refusal, cut", NewChannelFacts(name: "app", stage: .refused(longRefusal))),
            sheet("long name", NewChannelFacts(name: longChannel)),
            sheet("right to left, breaks the rule", NewChannelFacts(name: "Design Team"), rightToLeft: true),
            sheet("right to left, refused", NewChannelFacts(name: "app", stage: .refused("Channel name 'app' is already taken.")), rightToLeft: true),
        ]
    }
}
