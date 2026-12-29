import AppKit
import SailControls
import SailLook

/// A files tree not yet listed, or a file not yet read (DESIGN-SYSTEM.md section 3.6, "Every wait": Files, a file being read):
/// bars where its rows or its lines will stand (``Shape``), the kit's ``Skeleton``, so nothing shows for
/// ``Look/Timing/skeletonDelay`` and a fast answer flashes nothing; from ``Look/Timing/slowSaid`` one line under them saying
/// what it waits on (``SlowLine``), where it is given one. Its content takes its place by ``Motion/arrive(_:after:shown:)``.
/// Drawn, never hit. VoiceOver hears `said`.
@MainActor
final class FilesSkeleton: NSView {
    /// What its bars stand for.
    enum Shape: Equatable {
        /// A tree's rows on the tree's own grid (``RowStyle/tree``), each at its row's depth where its name starts.
        case tree
        /// A file's lines of text, each a code line tall, from `start` in and `top` down: where the text's first line begins.
        case text(start: Double, top: Double)
    }

    /// How deep each row of a tree stands, folders with what they hold, as a tree reads; its bar as wide as a skeleton's title
    /// row after row.
    static let depths = [0, 1, 1, 0, 0]

    var look: Look {
        didSet {
            bars.forEach { $0.look = look }
            slow?.look = look
        }
    }

    let shape: Shape
    let bars: [Skeleton]
    let slow: SlowLine?

    init(_ shape: Shape = .tree, said: String, waitsOn: String?, look: Look) {
        self.shape = shape
        self.look = look
        bars = Self.depths.indices.map { index in
            let bar = Skeleton(width: SkeletonMeasure.titles[index % SkeletonMeasure.titles.count], look: look)
            bar.row = index
            return bar
        }
        slow = waitsOn.map { SlowLine($0, look: look) }
        super.init(frame: .zero)
        bars.forEach(addSubview)
        slow.map(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(said)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// Whether it showed: its wait ran past ``Look/Timing/skeletonDelay``, so its content fades in where it stood.
    var shown: Bool {
        bars.first?.shown == true
    }

    /// It goes on from a skeleton that `showed` in its place until now (a ticket's wait, then the listing's): it stands at once,
    /// with no second quiet and no second fade in.
    func carry(on showed: Bool) {
        guard showed else { return }
        for bar in bars {
            bar.stand(.skeleton)
            bar.layer?.removeAnimation(forKey: Motion.fadeKey)
        }
    }

    /// Where a row's name starts at `depth`: past the row's margin, its indent and its disclosure's slot.
    private static func start(_ depth: Int) -> Double {
        RowStyle.tree.margin + RowStyle.tree.leading + Double(depth) * RowStyle.indent + TreeRowCell.slot + TreeRowCell.gap
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let (row, top): (Double, Double) = switch shape {
        case .tree: (RowStyle.tree.height, 0)
        case let .text(_, top): (TextStyle<TextFace.Mono>.code.lineHeight, top)
        }
        for (index, bar) in bars.enumerated() {
            let size = bar.intrinsicContentSize
            let (x, wide): (Double, Double) = switch shape {
            case .tree:
                (Self.start(Self.depths[index]), max(min(Double(size.width), width - Self.start(Self.depths[index]) - RowStyle.tree.margin), 0))
            case let .text(start, _):
                (start, (max(width - start - Look.Space.l, 0) * SkeletonMeasure.parts[index % SkeletonMeasure.parts.count]).rounded())
            }
            bar.frame = NSRect(x: rightToLeft ? width - x - wide : x, y: top + Double(index) * row + ((row - Double(size.height)) / 2).rounded(), width: wide, height: Double(size.height))
        }
        guard let slow else { return }
        let words = slow.intrinsicContentSize, x = Self.start(0), wide = max(min(Double(words.width), width - x - RowStyle.tree.margin), 0)
        slow.frame = NSRect(x: rightToLeft ? width - x - wide : x, y: top + Double(bars.count) * row, width: wide, height: Double(words.height))
    }
}
