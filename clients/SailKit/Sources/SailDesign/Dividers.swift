import Foundation

/// A pane's width as a person drags its divider (DESIGN-SYSTEM.md section 4.5): never under its least nor over its most, at its
/// standard until they drag it and again once they double-click the divider. A drag is measured from where it began, so the width
/// follows the pointer and never drifts, and is kept in whole points, so the hairline beside it stays crisp.
public struct PaneWidth: Equatable, Sendable {
    public let least: Double
    public let standard: Double
    public let most: Double

    public init(least: Double, standard: Double, most: Double) {
        self.least = least
        self.standard = standard
        self.most = most
    }

    /// The side of the pane its divider stands on, in the reading direction: the side panel's and the threads' trailing edge, a
    /// drawer's leading one.
    public enum Edge: Equatable, Sendable {
        case leading, trailing
    }

    /// `width` kept between its least and its most.
    public func clamped(_ width: Double) -> Double {
        min(max(width, least), most)
    }

    /// The width a pane `from` wide takes as its divider on `edge` is dragged `by` points across the window (rightward positive):
    /// toward the trailing side a trailing edge widens it and a leading edge narrows it, mirrored right to left; in whole points,
    /// clamped.
    public func dragged(from: Double, by: Double, edge: Edge, rightToLeft: Bool) -> Double {
        let toTrailing = rightToLeft ? -by : by
        return clamped((from + (edge == .trailing ? toTrailing : -toTrailing)).rounded())
    }

    /// The width a pane `from` wide takes after `steps` nudges (VoiceOver's increment, negative its decrement), each
    /// ``DividerMeasure/nudge`` wide, clamped.
    public func nudged(from: Double, steps: Int) -> Double {
        clamped((from + Double(steps) * DividerMeasure.nudge).rounded())
    }

    /// The width a defaults entry holds for it, read back clamped: its standard where it holds nothing, or nothing that is a
    /// finite number.
    public func read(_ remembered: Any?) -> Double {
        guard let width = remembered as? Double, width.isFinite else { return standard }
        return clamped(width)
    }
}

/// A pane divider's measures: the crisp line it draws, the invisible strip centred on it that takes the pointer, and how far one
/// nudge of it moves the pane.
public enum DividerMeasure {
    public static let line = Look.hairline
    public static let hit = 6.0
    public static let nudge = Look.Space.l
}

/// A pane's width as this person last chose it on this Mac, under the pane's own defaults key: read back clamped
/// (``PaneWidth/read(_:)``), kept clamped as a drag ends, and forgotten by a double-click, which puts the standard back.
public struct RememberedWidth {
    public let key: String
    public let span: PaneWidth
    private let defaults: UserDefaults

    public init(key: String, span: PaneWidth, defaults: UserDefaults = .standard) {
        self.key = key
        self.span = span
        self.defaults = defaults
    }

    /// The width remembered, or the standard.
    public var width: Double {
        span.read(defaults.object(forKey: key))
    }

    /// `width`, clamped, remembered.
    public func keep(_ width: Double) {
        defaults.set(span.clamped(width), forKey: key)
    }

    /// Nothing remembered: the standard from now on.
    public func forget() {
        defaults.removeObject(forKey: key)
    }
}
