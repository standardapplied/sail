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

    /// The keys of the lines in `lines` whose steps are open.
    static func open(in lines: [ThreadLine]) -> Set<ThreadLine.Key> {
        Set(lines.compactMap { (line: ThreadLine) -> ThreadLine.Key? in
            if case let .message(.steps(steps)) = line.facts, steps.open { line.key } else { nil }
        })
    }
}

/// Where the steps' rows and the conversation's view stand on screen, kept apart from what the view observes: a scroll moves them
/// every frame, and nothing draws again for it.
@MainActor
final class StepsPlaces {
    var folds: [ThreadLine.Key: ClosedRange<Double>] = [:]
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
