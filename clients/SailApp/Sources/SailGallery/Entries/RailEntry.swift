import AppKit
import SailControls
import SailLook
import SailShell

/// The labelled rail on the window's chrome beside the sheet's top leading corner and its hairline
/// edge: each place chosen in turn, the Inbox saying how many
/// items are open; with the Channels switch off; a place under the pointer; the account's menu open.
@MainActor
extension GalleryEntry {
    static let rail = GalleryEntry(name: "rail", title: "The rail", columns: 4, specimens: rails)

    /// As tall as shows every place and the account at the foot with room between; as wide as
    /// shows the sheet's corner and hairline edge beside it.
    static let railTall = 440.0, railWide = 240.0

    static func rails(look: Look, mono _: LabelFont) -> [Specimen] {
        let all = Rail.Item.shown(channels: true), off = Rail.Item.shown(channels: false)
        return [
            railed("Channels chosen", all, chosen: .channels, look: look),
            railed("the Inbox chosen, 2 open", all, chosen: .inbox, look: look),
            railed("Workspaces chosen", all, chosen: .workspaces, look: look),
            railed("Sessions chosen", all, chosen: .sessions, look: look),
            railed("none open in the Inbox", all, chosen: .channels, open: 0, look: look),
            railed("the Channels switch off", off, chosen: .workspaces, look: look),
            railed("Sessions under the pointer", all, chosen: .channels, look: look) { rail in
                rail.button(.sessions).map { Hover.put(over: $0, true) }
            },
            railed("the account's menu open", all, chosen: .channels, look: look) { $0.menuOpen = true },
        ]
    }

    /// A rail of `items` on the chrome, `chosen` chosen and the Inbox saying `open`; put in its
    /// state by `put` once it stands.
    static func railed(_ label: String, _ items: [Rail.Item], chosen: Rail.Item, open: Int = 2, look: Look, put: @escaping @MainActor (Rail) -> Void = { _ in }) -> Specimen {
        let rail = Rail(look: look, items: items)
        rail.inboxOpen = open
        rail.show(chosen)
        let chrome = Chrome(look: look), sheet = SectionSheet(), edge = CardEdge(look: look)
        sheet.layer?.backgroundColor = NSColor(Tint(look.surface)).cgColor
        chrome.addSubview(rail)
        chrome.addSubview(sheet)
        edge.place(around: sheet, in: chrome)
        let size = NSSize(width: railWide, height: railTall)
        chrome.frame = NSRect(origin: .zero, size: size)
        rail.frame = NSRect(x: 0, y: 0, width: Rail.width, height: railTall)
        sheet.frame = NSRect(x: Rail.width, y: 0, width: railWide - Rail.width, height: railTall)
        return Specimen(label: label, view: chrome, size: size) { _ in
            chrome.layoutSubtreeIfNeeded()
            put(rail)
            rail.show(chosen)
        }
    }
}

/// The window's chrome, the ground the rail and the band stand on.
@MainActor
final class Chrome: NSView {
    let look: Look

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.chrome)).setFill()
        bounds.fill()
    }
}
