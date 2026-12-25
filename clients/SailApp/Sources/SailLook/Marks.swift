import AppKit
import SailVT

/// What a control draws in a colour or turned over to ink, by token: what the calm look counts, so
/// it cannot erode unseen.
package enum Mark: Equatable, Sendable {
    /// A line in the focus: a button's ring, the edge of a field that holds the keys. The focus is the ink, as words are, so a
    /// control says it draws one (``marks(focus:)``) rather than the count reading it from a colour.
    case focusLine
    case errorFill
    case errorInk
    /// A fill in the accent, flare: what needs you, the Inbox's badge, at most one in a pane (DESIGN-SYSTEM.md section 3.2). Never
    /// an action's: every primary is turned over to ink.
    case accentFill
    /// The primary action while it is off: `well-2` under `ink-3`, never a dimmed ink, still the view's one primary.
    case offPrimary
    /// A fill turned over to ink, at rest, hovered or pressed: the primary action, a checked mark, the company's tile, a tooltip.
    case inverseFill
    /// A neutral fill and its area in points: grey on paper, which paper and ink draws nowhere at rest.
    case neutralFill(Double)
    /// The chosen tile under a chosen item: the one grey that says which is chosen.
    case chosenTile
}

/// A view that draws marks of its own.
@MainActor package protocol Marked {
    var drawnMarks: [Mark] { get }
}

package extension Look {
    /// The error's tokens.
    var errors: [RGB] {
        [error, errorHover, errorPressed]
    }

    /// What a fill of `area` points inside the card draws: turned over to ink, the error, or a
    /// neutral grey (ink at any strength, or an opaque tone that is neither a ground (the chrome, the
    /// panel, the page, what floats), a banner's ground, a field's nor an ink of its own). `inControl`, a fill inside a control (a segment's track, a well),
    /// a ground's tone is grey too: there it reads as a well, not as the paper.
    func marks(fill: Tint?, area: Double, inControl: Bool = false) -> [Mark] {
        guard let fill, fill.alpha > 0 else { return [] }
        if fill.rgb == accent, fill.alpha >= 1 { return [.accentFill] }
        if (fill.rgb == inverse && fill.alpha >= 1) || fill == inverseHover || fill == inversePressed { return [.inverseFill] }
        if errors.contains(fill.rgb), fill.alpha >= 1 { return [.errorFill] }
        if fill == fillChosen { return [.chosenTile] }
        guard area > 0, fill != field else { return [] }
        let grounds = [chrome, panel, canvas, surface, surfacePop, palette.background] + BannerTone.allCases.map { BannerPaint($0, look: self).fill }
        let inks = [onError, onInverse, onAccent]
        if inControl, grounds.contains(fill.rgb) { return [.neutralFill(area)] }
        return grounds.contains(fill.rgb) || inks.contains(fill.rgb) ? [] : [.neutralFill(area)]
    }

    /// What a line or words in `line` draw: the error's ink is a mark; any other ink is none.
    func marks(line: Tint?) -> [Mark] {
        guard let line, line.alpha > 0 else { return [] }
        return errors.contains(line.rgb) ? [.errorInk] : []
    }

    /// The focus's line where a control `drawn` it.
    func marks(focus drawn: Bool) -> [Mark] {
        drawn ? [.focusLine] : []
    }
}

/// Every mark drawn in `view` and under it; a hidden view draws none.
@MainActor package func marks(in view: NSView) -> [Mark] {
    guard !view.isHidden else { return [] }
    return ((view as? Marked)?.drawnMarks ?? []) + view.subviews.flatMap { marks(in: $0) }
}

/// Every mark drawn in `window`: its content, its attached sheet and its child windows.
@MainActor package func marks(in window: NSWindow) -> [Mark] {
    let content = window.contentView.map { marks(in: $0) } ?? []
    let sheet = window.attachedSheet.map { marks(in: $0) } ?? []
    let children = (window.childWindows ?? []).filter(\.isVisible).flatMap { marks(in: $0) }
    return content + sheet + children
}
