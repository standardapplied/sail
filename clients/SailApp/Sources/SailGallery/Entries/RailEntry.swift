import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell

/// The Company Rail on the window's chrome: the company's tile with its indicator, Configure, Theme and the avatar at its foot;
/// signed out, the avatar alone; the tile, Configure and the avatar under the pointer; the account's menu open.
@MainActor
extension GalleryEntry {
    static let rail = GalleryEntry(name: "rail", title: "The Company Rail", columns: 4, specimens: rails)

    /// As tall as shows the tile and the foot with room between; as wide as shows the content's edge beside it.
    static let railTall = 440.0, railWide = 160.0

    static func rails(look: Look, mono _: LabelFont) -> [Specimen] {
        [
            railed("signed in: the company's tile, Configure, Theme, the avatar", look: look),
            railed("signed out: Theme and the avatar alone", signedIn: false, look: look),
            railed("the tile under the pointer", look: look) { Hover.put(over: $0.tile, true) },
            railed("Configure under the pointer", look: look) { Hover.put(over: $0.configure, true) },
            railed("the avatar under the pointer", look: look) { Hover.put(over: $0.account, true) },
            railed("the account's menu open", look: look) { $0.menuOpen = true },
            railed("a company of one word", company: Company.of(named: "harbor.dev"), look: look),
        ]
    }

    /// A rail on the chrome, signed in to `company` or not; put in its state by `put` once it stands.
    static func railed(
        _ label: String, signedIn: Bool = true, company: Company = GalleryEntry.company, look: Look, put: @escaping @MainActor (Rail) -> Void = { _ in }
    ) -> Specimen {
        let rail = Rail(look: look)
        rail.company = signedIn ? company : nil
        rail.avatar = signedIn ? .initial("A") : .person
        let chrome = Chrome(look: look)
        chrome.addSubview(rail)
        let size = NSSize(width: railWide, height: railTall)
        chrome.frame = NSRect(origin: .zero, size: size)
        rail.frame = NSRect(x: 0, y: 0, width: Rail.width, height: railTall)
        return Specimen(label: label, view: chrome, size: size) { _ in
            chrome.layoutSubtreeIfNeeded()
            put(rail)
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
