import AppKit
import Foundation
import SailKitTestSupport
@testable import SailControls
import SailDesign
import SailLook
import Testing

/// `Card.fitting` keeps a card's words to two lines by cutting a name in its middle, measured as the
/// card draws them, at the width the card takes: the widest card, and the card at the least window
/// (480 pt, less the rail and the card's margins). And the card as a terminal pane stands it, in
/// each state the pane shows: balanced, and turning the spinner only while it waits. No window is
/// shown.
@MainActor @Suite struct CardFittingTests {
    init() {
        ExitWatch.install()
    }

    static let sentence = { (tab: String) in "\(tab) is still running: the keyboard is with your other window or Mac." }
    nonisolated static let widths = [420.0, 384.0]

    /// A card of `width` saying `words`, laid out as the workbench lays it out.
    static func card(saying words: String, width: Double) -> Card {
        let card = Card(look: .light)
        card.show(words)
        let room = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
        card.translatesAutoresizingMaskIntoConstraints = false
        room.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: room.leadingAnchor), card.topAnchor.constraint(equalTo: room.topAnchor),
            card.widthAnchor.constraint(equalToConstant: width),
        ])
        room.layoutSubtreeIfNeeded()
        return card
    }

    /// A shown card's mark is drawn there and then, on the main thread, at the screen's scale: its
    /// layer holds the bitmap, never a drawing handler for AppKit to call later from another thread.
    @Test func theMarkIsDrawnWhenShownAndNotLeftForLater() throws {
        for tone in BannerTone.allCases {
            let card = Self.card(saying: "harbor is still running.", width: 420)
            card.show("harbor is still running.", tone: tone)
            let contents = try #require(card.markContents as CFTypeRef?, "the \(tone) card's mark has no contents")
            try #require(CFGetTypeID(contents) == CGImage.typeID, "the \(tone) card's mark is \(String(describing: card.markContents)), not a bitmap")
            #expect((contents as! CGImage).width == Int(Banner.mark * 2), "the \(tone) card's mark is not at the scale of 2")
        }
    }

    /// A mark made into an image for a run of text is a bitmap already drawn: nothing in it is
    /// left for AppKit to draw later.
    @Test func aMarksImageIsDrawnWhenMade() throws {
        let image = MarkImage.image(.error, side: 12, ink: Tint(Look.light.error), scale: 2)
        #expect(!image.representations.isEmpty && !image.representations.contains { $0 is NSCustomImageRep }, "\(image.representations)")
        #expect(image.size == NSSize(width: 12, height: 12))
    }

    /// An arc after a stroke that ends elsewhere starts a line of its own, as an SVG's next path
    /// does: Copy's sheet behind is not joined to the sheet before it, across the gap between them
    /// (at 7.25, 12.75 of its grid), by a line from where the front sheet's outline ends; its own
    /// line is drawn (at 3.5, 9).
    @Test func anArcIsNeverJoinedToTheStrokeBeforeIt() throws {
        let image = try #require(MarkImage.bitmap(.copy, side: 48, ink: Look.light.text, scale: 1))
        let pixels = NSBitmapImageRep(cgImage: image), unit = 48 / LineIcon.side
        let alpha = { (x: Double, y: Double) in pixels.colorAt(x: Int(x * unit), y: Int(y * unit))?.alphaComponent ?? -1 }
        #expect(alpha(7.25, 12.75) == 0, "the gap is inked: \(alpha(7.25, 12.75))")
        #expect(alpha(3.5, 9) > 0.9, "the sheet behind is not drawn: \(alpha(3.5, 9))")
    }

    /// A tab of the longest workspace name the server allows, and a long rename, are cut in the
    /// middle so the card keeps to two lines (60 pt) at each width.
    @Test(arguments: widths)
    func aLongNameIsCutSoTheCardKeepsToTwoLines(_ width: Double) {
        for name in ["harbor · " + String(repeating: "n", count: 63), String(repeating: "a renamed tab that goes on and on ", count: 4)] {
            let said = Card.fitting(name, width: width, in: Self.sentence)
            let card = Self.card(saying: said, width: width)
            #expect(said.contains("…") && said.hasSuffix(" is still running: the keyboard is with your other window or Mac."), "\(said)")
            #expect(Double(card.frame.height) <= 60, "at \(width) pt the card is \(card.frame.height) pt: \(said)")
        }
        #expect(Card.fitting("harbor · dock", width: width, in: Self.sentence) == Self.sentence("harbor · dock"), "a short name is left whole")
    }

    /// When the words around the name need more than two lines on their own, no cut can win, so the
    /// name is left whole rather than cut to its ends.
    @Test(arguments: widths)
    func aNameIsLeftWholeWhenNoCutCanFit(_ width: Double) {
        let long = { (name: String) in "\(name) " + String(repeating: "and the words around it go on ", count: 12) }
        let name = "harbor · " + String(repeating: "n", count: 63)
        #expect(Card.fitting(name, width: width, in: long) == long(name))
    }

    /// The terminal pane's states as it shows them: what each says, in which tone, whether it
    /// waits, and what it offers.
    static let states: [(words: String, tone: BannerTone, working: Bool, button: String?, second: String?)] = [
        ("Connecting to harbor · agy on the runner", .info, true, nil, nil),
        ("Starting Claude Code in harbor · agy, with your key", .info, true, nil, nil),
        ("Reconnecting to harbor · agy…", .info, true, "Reconnect Now", nil),
        ("Reconnecting to this Mac's terminal host", .info, true, nil, nil),
        ("Ending this terminal on the runner…", .info, true, nil, nil),
        ("The runner does not answer.", .warning, false, "Reconnect Now", nil),
        ("The runner restarted, which ends every session it held.", .warning, false, "Open Again", nil),
        ("This terminal ended while you were away.", .warning, false, "Open a New One", "Close"),
        ("No Claude Code login stored for uday, so a Claude Code session cannot start in pier.", .warning, false, "Close", nil),
        ("The terminal screen could not be made: the font has no glyph for the cell.", .error, false, nil, nil),
        ("Typing here is paused: you took the keyboard in another window or on another Mac.", .info, false, "Take Keyboard", nil),
    ]

    /// A card stood in a pane `width` wide as the terminal pane stands it: centred, near its foot,
    /// at least 16 pt in from each side; in a window that is never shown.
    static func pane(_ look: Look, width: Double, direction: NSUserInterfaceLayoutDirection = .leftToRight) -> (Card, NSWindow) {
        let pane = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 400)), under = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
        pane.addSubview(under)
        let window = NSWindow(contentRect: pane.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        let card = Card(look: look)
        card.userInterfaceLayoutDirection = direction
        card.stand(in: pane, .above, under, held: [
            card.centerXAnchor.constraint(equalTo: pane.centerXAnchor),
            card.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -Look.Space.x3l),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: pane.leadingAnchor, constant: Look.Space.l),
        ])
        return (card, window)
    }

    static func show(_ state: (words: String, tone: BannerTone, working: Bool, button: String?, second: String?), on card: Card, in window: NSWindow) {
        card.show(state.words, tone: state.tone, working: state.working, button: state.button, second: state.second)
        window.layoutIfNeeded()
    }

    /// The buttons a card shows, each by its face (its alignment rectangle) in the card.
    static func faces(_ card: Card) -> [(title: String, box: NSRect)] {
        card.subviews.compactMap { $0 as? SailButton }.filter { !$0.isHidden }.map { ($0.title, $0.alignmentRect(forFrame: $0.frame)) }
    }

    /// Every state, in both looks, in a wide pane and a narrow one: the card as wide as its words
    /// on one line (or its actions), at most 420 pt and 16 pt in from the pane's sides, its words
    /// wrapping only where that width cannot hold them on one line; the mark and the words centred
    /// together, the actions centred under them inside its padding, the primary first; the card as
    /// tall as what it holds. The reconnecting card of the owner's screenshot keeps to one line.
    @Test(arguments: [Look.light, .dark], [900.0, 300.0])
    func everyStateIsBalanced(_ look: Look, _ paneWidth: Double) {
        let (card, window) = Self.pane(look, width: paneWidth)
        for state in Self.states {
            Self.show(state, on: card, in: window)
            let bounds = card.bounds, words = card.said.frame, mark = card.markBox, faces = Self.faces(card)
            let room = Double(bounds.width) - 2 * Banner.padding - Banner.mark - Banner.gap, unwrapped = card.said.unwrappedWidth
            let said = "\(state.words) in a \(paneWidth) pt pane: the card at \(card.frame), the mark at \(mark), the words at \(words), the actions at \(faces)"
            #expect(Double(card.frame.width) <= min(Card.width, paneWidth - 2 * Look.Space.l) + 0.5 && Double(card.frame.minX) >= Look.Space.l - 0.5, "\(said)")
            #expect(abs(Double(words.width) - min(unwrapped, room)) < 0.5, "the words wrap where they need not, or overflow: \(said)")
            let actions = faces.first.flatMap { first in faces.last.map { Double($0.box.maxX - first.box.minX) } } ?? 0
            let natural = 2 * Banner.padding + max(Banner.mark + Banner.gap + unwrapped, actions)
            #expect(abs(Double(card.frame.width) - min(natural, Card.width, paneWidth - 2 * Look.Space.l)) < 0.5, "the card is not as wide as what it holds: \(said)")
            #expect(abs(Double(mark.minX) - Double(bounds.width - words.maxX)) <= 1 && Double(mark.minX) >= Banner.padding - 0.5, "the mark and the words are not centred together: \(said)")
            #expect(abs(Double(words.minX - mark.maxX) - Banner.gap) < 0.5 && abs(Double(words.minY) - Banner.padding) < 0.5, "\(said)")
            #expect(faces.map(\.title) == [state.button, state.second].compactMap(\.self), "\(said)")
            if let first = faces.first?.box, let last = faces.last?.box {
                #expect(abs(Double(first.minX + last.maxX) / 2 - Double(bounds.midX)) <= 1, "the actions are not centred in the card: \(said)")
                #expect(Double(first.minX) >= Banner.padding - 0.5 && Double(first.minY) >= Double(max(words.maxY, mark.maxY)) + Look.Space.m - 0.5, "\(said)")
                #expect(abs(Double(bounds.maxY - last.maxY) - Banner.padding) < 0.5, "the card is not as tall as what it holds: \(said)")
            } else {
                #expect(abs(Double(bounds.maxY - max(words.maxY, mark.maxY)) - Banner.padding) < 0.5, "the card is not as tall as its words: \(said)")
            }
        }
        Self.show(Self.states[2], on: card, in: window)
        if paneWidth > Card.width {
            #expect(Double(card.frame.width) < Card.width && abs(card.said.frame.height - card.said.height(width: SelectableText.unwrapped)) < 0.5, "the reconnecting card wraps at \(card.frame)")
        }
    }

    /// Right to left the card is the same, mirrored: the mark at the words' right, the primary at
    /// the right of the secondary, the two still centred.
    @Test func rightToLeftTheCardIsMirrored() throws {
        let (card, window) = Self.pane(.light, width: 900, direction: .rightToLeft)
        Self.show(Self.states[7], on: card, in: window)
        let words = card.said.frame, mark = card.markBox, faces = Self.faces(card)
        #expect(abs(Double(words.maxX + Banner.gap - mark.minX)) < 0.5 && abs(Double(card.bounds.width - mark.maxX) - Double(words.minX)) <= 1, "the mark at \(mark), the words at \(words)")
        let primary = try #require(faces.first { $0.title == "Open a New One" }?.box), secondary = try #require(faces.first { $0.title == "Close" }?.box)
        #expect(primary.minX >= secondary.maxX && abs(Double(secondary.minX + primary.maxX) / 2 - Double(card.bounds.midX)) <= 1, "\(faces)")
    }

    /// While the card says something under way (connecting, starting an agent, reconnecting,
    /// ending), the app's spinner turns where its mark stands and no mark is drawn; in every other
    /// state (a warning, an error, Open Again, the keyboard) the mark stands and no spinner is in the
    /// card; hidden, none turns. Under Reduce Motion it stands still.
    @Test func theSpinnerTurnsInTheMarksPlaceWhileTheCardWaitsAndOnlyThen() {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = false
        let (card, window) = Self.pane(.dark, width: 900)
        for state in Self.states {
            Self.show(state, on: card, in: window)
            let spinner = card.spinner, mark = card.markBox
            #expect(card.working == state.working && spinner.ring.isTurning == state.working && card.mark.isHidden == state.working, "\(state.words): working \(card.working)")
            #expect((spinner.superview === card) == state.working && (spinner.window != nil) == state.working, "\(state.words): the spinner is in \(String(describing: spinner.superview))")
            if state.working {
                #expect(abs(Double(spinner.frame.midX - mark.midX)) < 0.5 && abs(Double(spinner.frame.midY - mark.midY)) < 0.5 && spinner.frame.width == SpinnerRing.size, "\(state.words): the spinner at \(spinner.frame), the mark at \(mark)")
            }
        }
        Self.show(Self.states[2], on: card, in: window)
        motion.reduced = true
        #expect(card.working && !card.spinner.ring.isTurning, "the spinner turns under Reduce Motion")
        motion.reduced = false
        #expect(card.spinner.ring.isTurning)
        card.hide()
        #expect(!card.working && !card.spinner.ring.isTurning && card.spinner.window == nil, "a hidden card's spinner turns")
    }
}
