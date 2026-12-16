import AppKit
import SailAPI
import SailLook

/// The look at what deleting a thread's stopped computer would lose, as its sheet shows it: under way, what Sail found, or why it
/// could not look.
public enum DeleteLook: Equatable, Sendable {
    case looking
    case looked(ComputerHoldings)
    case failed(String)
}

/// Delete computer's sheet (V8 rule 16): the kit's destructive sheet, its title asking, its body saying what a delete does, and under
/// it the look at what the computer holds (``ComputerLossList``): a quiet line while Sail looks, then exactly what it found
/// (``ComputerLoss``), or why it could not look with Look again. Cancel is the default; Delete computer, in the one semantic colour,
/// is on only once Sail looked, whatever it found, and sends that look's word (``confirms``). Nothing is deleted unless the person
/// presses it.
@MainActor
public final class DeleteComputerSheet {
    public let sheet: Sheet
    package let list: ComputerLossList
    /// What the look says now.
    public private(set) var facts = DeleteLook.looking

    public init(look: Look, titleFont: TitleFont, mono: LabelFont) {
        list = ComputerLossList(look: look, mono: mono)
        sheet = Sheet(
            title: ComputerWords.deleteTitle, body: ComputerWords.deleteBody, list: Sheet.Listed(list, keys: list.scroll, tall: ComputerLossList.tall),
            confirm: ComputerWords.delete, kind: .destructivePrimary, look: look, titleFont: titleFont
        )
        show(.looking)
    }

    /// Look again pressed, where the look failed.
    public var onLookAgain: @MainActor () -> Void {
        get { list.onLookAgain }
        set { list.onLookAgain = newValue }
    }

    public func show(_ facts: DeleteLook) {
        self.facts = facts
        list.show(facts)
        if case .looked = facts { sheet.confirm.isEnabled = true } else { sheet.confirm.isEnabled = false }
    }

    /// The word of the look the person confirms: nil until Sail looked.
    public var confirms: String? {
        if case let .looked(holdings) = facts { holdings.confirm } else { nil }
    }

    public var look: Look {
        get { sheet.look }
        set {
            sheet.look = newValue
            list.look = newValue
        }
    }
}

/// What deleting a thread's computer would lose, as its sheet lists it on the sheet's column, scrolling where it runs long: a quiet
/// line while Sail looks; why it could not, in the error's ink, with Look again under it; else each line of ``ComputerLoss`` in its
/// own style: a repository's path strong, each kind counted, its first names in the code face, the rest counted small, what Sail
/// cannot see small and a paragraph apart.
@MainActor
package final class ComputerLossList: NSView {
    /// How tall the list stands in its sheet, whatever it holds.
    package static let tall = 220.0

    package let scroll: QuietScrollView
    package let words = Words.wrapping(copyable: true)
    package let again: SailButton
    var onLookAgain: @MainActor () -> Void = {}
    private let page = Page()
    private let mono: LabelFont
    private var facts = DeleteLook.looking

    package var look: Look {
        didSet {
            scroll.look = look
            again.look = look
            show(facts)
        }
    }

    init(look: Look, mono: LabelFont) {
        self.look = look
        self.mono = mono
        scroll = QuietScrollView(look: look)
        again = SailButton(ComputerWords.lookAgain, kind: .secondary, size: .small, look: look, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: Sheet.width, height: Self.tall))
        page.addSubview(words)
        scroll.documentView = page
        scroll.setAccessibilityLabel(ComputerWords.loses)
        again.target = self
        again.action = #selector(lookAgain(_:))
        again.isHidden = true
        addSubview(scroll)
        addSubview(again)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    @objc private func lookAgain(_: Any?) {
        onLookAgain()
    }

    package func show(_ facts: DeleteLook) {
        self.facts = facts
        words.attributedStringValue = said(facts)
        if case .failed = facts { again.isHidden = false } else { again.isHidden = true }
        needsLayout = true
        layoutSubtreeIfNeeded()
        scroll.scrollToTop()
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), column = width - 2 * SheetMeasure.padding, size = again.intrinsicContentSize
        let foot = again.isHidden ? 0 : Double(size.height) + SheetMeasure.gap
        let box = NSRect(x: SheetMeasure.padding, y: Double(bounds.height) - foot + SheetMeasure.gap / 2, width: Double(size.width), height: Double(size.height))
        if !again.isHidden { again.frame = again.frame(forAlignmentRect: userInterfaceLayoutDirection == .rightToLeft ? NSRect(x: width - Double(box.maxX), y: Double(box.minY), width: Double(box.width), height: Double(box.height)) : box) }
        let tall = Double(words.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: column, height: .greatestFiniteMagnitude)).height ?? 0)
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: max(0, Double(bounds.height) - foot))
        words.frame = NSRect(x: SheetMeasure.padding - NSTextField.labelPadding, y: 0, width: column, height: tall)
        page.frame = NSRect(x: 0, y: 0, width: width, height: max(tall, Double(scroll.frame.height)))
    }

    /// What the list scrolls: its words on the sheet's column, set from the reading direction's edge.
    private final class Page: NSView {
        override var isFlipped: Bool {
            true
        }

        override func layout() {
            super.layout()
            for case let words as NSTextField in subviews {
                words.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
            }
        }
    }

    /// What it says of `facts`, a line each, a paragraph apart where a new part begins, the work named in the code face.
    package func said(_ facts: DeleteLook) -> NSAttributedString {
        let text = NSMutableAttributedString()
        func line(_ words: String, _ font: NSFont, _ ink: Tint, gap: Bool = false) {
            if text.length > 0 { text.append(NSAttributedString(string: gap ? "\n\n" : "\n")) }
            text.append(Draw.text(words, font, ink))
        }
        let label = NSFont.interface(.label), strong = NSFont.interface(.labelStrong), small = NSFont.interface(.small), code = mono.font(.code) as NSFont
        switch facts {
        case .looking:
            line(ComputerWords.looking, label, look.textSecondary)
        case let .failed(why):
            line(ComputerWords.lookFailed(why), label, Tint(look.error))
        case let .looked(holdings):
            for said in ComputerLoss(holdings).lines {
                switch said {
                case .shared, .nothing, .loses: line(said.said, label, look.text, gap: text.length > 0)
                case .unread: line(said.said, label, Tint(look.error), gap: text.length > 0)
                case .repository: line(said.said, strong, look.text, gap: true)
                case .missing: line(said.said, label, look.textSecondary, gap: true)
                case .kind: line(said.said, label, look.text)
                case .named: line(said.said, code, look.textSecondary)
                case .more: line(said.said, small, look.textSecondary)
                case .notSeen: line(said.said, small, look.textSecondary, gap: true)
                }
            }
        }
        return text
    }
}
