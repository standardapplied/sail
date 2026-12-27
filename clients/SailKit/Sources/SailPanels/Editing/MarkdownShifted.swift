import Foundation

/// A value an edit moves: a line by the units added before it, a block by the lines added before it.
public protocol MarkdownShiftable: Equatable, Sendable {
    func shifted(by delta: Int) -> Self
}

/// The outline's lines or blocks, kept so an edit costs work near where it falls and not through the file: the values from
/// ``from`` on are stored without the last ``by`` they were moved, which is added as each is read. A new edit moves the values
/// between where the pending move starts and where its own starts, so typing in one place moves nothing else.
public struct MarkdownShifted<Element: MarkdownShiftable>: RandomAccessCollection, Equatable, Sendable {
    private var stored: [Element]
    private var from = Int.max
    private var by = 0

    init(_ values: [Element]) {
        stored = values
    }

    public var startIndex: Int {
        0
    }

    public var endIndex: Int {
        stored.count
    }

    public subscript(index: Int) -> Element {
        index >= from ? stored[index].shifted(by: by) : stored[index]
    }

    public static func == (one: Self, other: Self) -> Bool {
        one.count == other.count && one.indices.allSatisfy { one[$0] == other[$0] }
    }

    /// `range` replaced by `values` (as they now stand), and every value after it moved by `delta`.
    mutating func replace(_ range: Range<Int>, with values: [Element], movingRestBy delta: Int) {
        if from < range.lowerBound {
            for index in from ..< range.lowerBound {
                stored[index] = stored[index].shifted(by: by)
            }
            from = range.lowerBound
        }
        let rest = range.lowerBound + values.count
        let pending = from == Int.max ? rest : Swift.max(rest, from - range.count + values.count)
        let moved = from == Int.max ? delta : by + delta
        stored.replaceSubrange(range, with: values)
        if delta != 0, rest < pending {
            for index in rest ..< Swift.min(pending, stored.count) {
                stored[index] = stored[index].shifted(by: delta)
            }
        }
        if moved == 0 || pending >= stored.count {
            from = Int.max
            by = 0
        } else {
            from = pending
            by = moved
        }
    }
}

extension MarkdownOutline.Line: MarkdownShiftable {
    public func shifted(by delta: Int) -> Self {
        Self(start: start + delta, end: end + delta, next: next + delta)
    }
}

extension MarkdownOutline.Block: MarkdownShiftable {
    public func shifted(by delta: Int) -> Self {
        Self(kind: kind, lines: (lines.lowerBound + delta) ..< (lines.upperBound + delta), afterItem: afterItem)
    }
}
