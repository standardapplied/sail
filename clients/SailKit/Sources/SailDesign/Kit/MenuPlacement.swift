#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Where a menu or a popover opens (DESIGN-SYSTEM.md section 5, Menu, Placement), as a pure function of its size, its trigger and
/// the window, in points with y growing down. It keeps ``MenuMeasure/gap`` from its trigger and ``MenuMeasure/margin`` from the
/// window's edges, and every rule is mirrored right to left.
public struct MenuPlacement: Equatable, Sendable {
    /// What opened it, which rules where it goes.
    public enum Trigger: Equatable, Sendable {
        /// An icon button or a row in the side panel or the rail (a row's `+`, its `⋯`, the avatar): beside it on its trailing side,
        /// the first row level with its top, growing down; else growing up from its bottom; with no room beside, under it (leading
        /// edges aligned), then over it.
        case side
        /// A button in a header or the band: under it, leading edges aligned; else trailing edges aligned; then over it.
        case header
        /// A right-click at the trigger's origin: the box's top-leading corner at the pointer, flipping across and up by room.
        case pointer
        /// A submenu of the row `trigger` is, in a box at `parent`: beside the parent box, first row level with the row; else the
        /// other side.
        case submenu(parent: CGRect)
        /// A pop-up button showing a value: under it; else over it.
        case popUp
    }

    /// The box's corner nearest its trigger, which it grows from as it opens.
    public enum Corner: Equatable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    public let frame: CGRect
    public let corner: Corner

    public init(size: CGSize, trigger rect: CGRect, _ kind: Trigger, window: CGRect, rightToLeft: Bool = false) {
        let room = window.insetBy(dx: MenuMeasure.margin, dy: MenuMeasure.margin)
        let width = min(Double(size.width), Double(room.width)), height = min(Double(size.height), Double(room.height))
        let gap = MenuMeasure.gap, pad = MenuMeasure.padding
        let fitsAcross = { (x: Double) in x >= Double(room.minX) && x + width <= Double(room.maxX) }
        let fitsDown = { (y: Double) in y >= Double(room.minY) && y + height <= Double(room.maxY) }
        let leading = rightToLeft ? Double(rect.maxX) - width : Double(rect.minX)
        let trailingAligned = rightToLeft ? Double(rect.minX) : Double(rect.maxX) - width
        let under = Double(rect.maxY) + gap, over = Double(rect.minY) - gap - height
        let down = Double(rect.minY) - pad, rising = Double(rect.maxY) + pad - height
        var x: Double, y: Double, up: Bool, against = false
        func vertical(_ first: Double, else second: Double) -> (Double, Bool) {
            fitsDown(first) ? (first, false) : (second, true)
        }
        switch kind {
        case .side:
            let beside = rightToLeft ? Double(rect.minX) - gap - width : Double(rect.maxX) + gap
            if fitsAcross(beside) {
                x = beside
                (y, up) = vertical(down, else: rising)
            } else {
                x = leading
                (y, up) = vertical(under, else: over)
            }
        case let .submenu(parent):
            let first = rightToLeft ? Double(parent.minX) - gap - width : Double(parent.maxX) + gap
            let other = rightToLeft ? Double(parent.maxX) + gap : Double(parent.minX) - gap - width
            against = !fitsAcross(first)
            x = against ? other : first
            (y, up) = vertical(down, else: rising)
        case .header:
            against = !fitsAcross(leading)
            x = against ? trailingAligned : leading
            (y, up) = vertical(under, else: over)
        case .popUp:
            x = leading
            (y, up) = vertical(under, else: over)
        case .pointer:
            let start = Double(rect.minX)
            against = !fitsAcross(rightToLeft ? start - width : start)
            x = rightToLeft != against ? start - width : start
            (y, up) = vertical(Double(rect.minY), else: Double(rect.minY) - height)
        }
        self.init(clamped: (x, y, width, height), room: room, up: up, against: against, rightToLeft: rightToLeft)
    }

    private init(clamped box: (x: Double, y: Double, width: Double, height: Double), room: CGRect, up: Bool, against: Bool, rightToLeft: Bool) {
        let x = min(max(box.x, Double(room.minX)), max(Double(room.minX), Double(room.maxX) - box.width))
        let y = min(max(box.y, Double(room.minY)), max(Double(room.minY), Double(room.maxY) - box.height))
        frame = CGRect(x: x, y: y, width: box.width, height: box.height)
        let fromRight = rightToLeft != against
        corner = up ? (fromRight ? .bottomRight : .bottomLeft) : (fromRight ? .topRight : .topLeft)
    }
}
