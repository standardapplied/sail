import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell

/// The rail on the window's chrome: the company's tile, the destinations (Home chosen, the Inbox counting 3), Configure and the
/// avatar at its foot; signed out, Terminals and the avatar alone; a destination chosen and under the pointer; the tile, Configure
/// and the avatar under the pointer; the account's menu open; a count past two digits.
@MainActor
extension GalleryEntry {
    static let rail = GalleryEntry(name: "rail", title: "The rail", columns: 4, specimens: rails)

    /// As tall as shows the tile and the foot with room between; as wide as shows the content's edge beside it.
    static let railTall = 440.0, railWide = 160.0

    static func rails(look: Look, mono _: LabelFont) -> [Specimen] {
        [
            railed("signed in: the company's tile, Home chosen, the Inbox counting 3, Configure, the avatar", look: look),
            railed("signed out: Terminals and the avatar alone", signedIn: false, look: look),
            railed("Terminals chosen, the Inbox counting 128", chosen: .terminals, count: 128, look: look),
            railed("the Inbox under the pointer", look: look) { Hover.put(over: $0.button(.inbox) ?? $0, true) },
            railed("the tile under the pointer", look: look) { Hover.put(over: $0.tile, true) },
            railed("Configure under the pointer", look: look) { Hover.put(over: $0.configure, true) },
            railed("the avatar under the pointer", look: look) { Hover.put(over: $0.account, true) },
            railed("the account's menu open", look: look) { $0.menuOpen = true },
            railed("a company the server names none of", company: .unnamed, look: look),
            railed("right to left", look: look, rightToLeft: true),
        ]
    }

    /// A rail on the chrome, signed in to `company` or not, `chosen` chosen and the Inbox counting `count`; put in its state by
    /// `put` once it stands.
    static func railed(
        _ label: String, signedIn: Bool = true, company: Company = GalleryEntry.company, chosen: Destination = .home, count: Int = 3, look: Look,
        rightToLeft: Bool = false, put: @escaping @MainActor (Rail) -> Void = { _ in }
    ) -> Specimen {
        let rail = Rail(look: look)
        rail.show(Rail.Facts(
            company: signedIn ? company : nil, destinations: Destination.offered(signedIn: signedIn), chosen: signedIn ? chosen : nil, counts: [.inbox: count]
        ))
        rail.avatar = signedIn ? .initial("A") : .person
        let chrome = Chrome(look: look)
        chrome.addSubview(rail)
        let size = NSSize(width: railWide, height: railTall)
        chrome.frame = NSRect(origin: .zero, size: size)
        rail.frame = NSRect(x: 0, y: 0, width: Rail.width, height: railTall)
        return Specimen(label: label, view: chrome, size: size, rightToLeft: rightToLeft) { _ in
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
