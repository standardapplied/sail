import SailDesign
import SailSession
import SwiftUI

/// Where a conversation scrolls once the person opens an agent's steps, so what opened is in view (owner, 27 Dec): nowhere where the
/// whole fold is in view already; else its foot to the view's foot, where it fits; else its first line to the view's top, so the line
/// the person pressed stays in sight. Pure: the fold's and the view's extents in one space, top to bottom.
public enum StepsReveal {
    /// Where to scroll for a fold standing over `fold` in a view showing `visible`; nil, nowhere.
    public static func anchor(fold: ClosedRange<Double>, visible: ClosedRange<Double>) -> UnitPoint? {
        let slack = 0.5
        if fold.lowerBound >= visible.lowerBound - slack, fold.upperBound <= visible.upperBound + slack { return nil }
        let fits = fold.upperBound - fold.lowerBound <= visible.upperBound - visible.lowerBound
        return fits && fold.lowerBound >= visible.lowerBound - slack ? .bottom : .top
    }

}

/// Which fold the person asked to see, apart from any view: set by their tap that opens it (never by a fold found open, as a thread
/// read again or a page of older lines brings), ready once its steps are read, let go once revealed, when they close it, or when
/// they scroll the conversation themselves meanwhile.
public struct StepsRevealAsk: Equatable, Sendable {
    public private(set) var pending: ThreadLine.Key?

    public init() {}

    /// The person tapped the fold of `key`, open or not before the tap.
    public mutating func tapped(_ key: ThreadLine.Key, wasOpen: Bool) {
        if !wasOpen {
            pending = key
        } else if pending == key {
            pending = nil
        }
    }

    /// The person scrolled the conversation: what they asked to see they have gone to find themselves.
    public mutating func scrolledByPerson() {
        pending = nil
    }

    /// The fold was brought into view.
    public mutating func revealed() {
        pending = nil
    }

    /// Whether `line` is the fold asked for, open with its steps read: its height is about to settle where it will stay.
    public func ready(_ line: ThreadLine) -> Bool {
        guard line.key == pending, case let .message(.steps(steps)) = line.facts else { return false }
        return steps.open && !steps.lines.isEmpty
    }
}

/// Where the steps' rows and the conversation's view stand on screen, kept apart from what the view observes: a scroll moves them
/// every frame, and nothing draws again for it.
@MainActor
final class StepsPlaces {
    var folds: [ThreadLine.Key: ClosedRange<Double>] = [:]
    /// The fold the person asked to see (``StepsRevealAsk``), and the wait for its height to settle.
    var ask = StepsRevealAsk()
    /// Whether the conversation, opened at its end, is still taken there as its rows take their heights (``OpeningPin``).
    var opening = OpeningPin()
    var settling: Task<Void, Never>?
    /// The view's top on screen, its height, and the insets of its scroll at its top and its foot (the bar's, the composer's).
    var top: Double?
    var height = 0.0, insetTop = 0.0, insetBottom = 0.0

    /// What the view shows of its scroll, on screen; nil before it is measured.
    var visible: ClosedRange<Double>? {
        guard let top, height > 0 else { return nil }
        let low = top + insetTop, high = top + height - insetBottom
        return low <= high ? low ... high : nil
    }
}
