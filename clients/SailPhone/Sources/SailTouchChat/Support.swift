import SailTouchLook
import SwiftUI
import UIKit

extension UIColor {
    /// A token as UIKit draws it.
    convenience init(_ tint: Tint) {
        self.init(red: CGFloat(tint.rgb.red) / 255, green: CGFloat(tint.rgb.green) / 255, blue: CGFloat(tint.rgb.blue) / 255, alpha: CGFloat(tint.alpha))
    }
}

/// Lays its children out in rows, wrapping to a new row where one does not fit: a card's buttons on a narrow phone.
public struct FlowLayout: Layout {
    var spacing: Double
    /// The rounding between the width a row was measured at and the width it is placed in, which must not wrap it.
    private static let slack = 0.5

    public init(spacing: Double = Look.Space.s) {
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let rows = rows(in: proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.reduce(0) { $0 + $1.height } + spacing * Double(max(0, rows.count - 1)))
    }

    public func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for row in rows(in: bounds.width, subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width = 0.0
        var height = 0.0
    }

    private func rows(in width: Double, _ subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let used = rows[rows.count - 1]
            if !used.indices.isEmpty, used.width + spacing + size.width > width + Self.slack { rows.append(Row()) }
            let last = rows.count - 1
            rows[last].width += (rows[last].indices.isEmpty ? 0 : spacing) + size.width
            rows[last].height = max(rows[last].height, size.height)
            rows[last].indices.append(index)
        }
        return rows
    }
}
