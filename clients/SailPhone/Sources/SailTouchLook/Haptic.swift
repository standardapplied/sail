import SwiftUI
import UIKit

/// The phone's haptics, by what each means (DESIGN-SYSTEM.md section 3.7, Haptics): few, and each means one thing. A screen asks by
/// meaning (``SwiftUI/View/haptic(_:trigger:)``; a UIKit view, ``play(_:)``) and never names a generator. Never on navigation, a
/// tab, the drawer or a sheet opening or closing, scrolling, a toggle, or content arriving; pull to refresh has the system's own.
public enum Haptic: Equatable, Sendable, CaseIterable {
    /// A message sent; a thread started.
    case sent
    /// An act that changed something elsewhere finished: saved, added, deleted, restored, signed in.
    case done
    /// The act was refused or failed, as its words appear.
    case refused
    /// A value stepping under the finger: the terminal's pinch size, a long press taking hold.
    case step
    /// The terminal's bell, once.
    case bell

    /// How a meaning feels: the system's own feedbacks, one each.
    public enum Feel: Equatable, Sendable {
        case lightImpact, success, error, selection, warning
    }

    /// The feel of this meaning.
    public var feel: Feel {
        switch self {
        case .sent: .lightImpact
        case .done: .success
        case .refused: .error
        case .step: .selection
        case .bell: .warning
        }
    }

    /// The feel as SwiftUI plays it.
    var feedback: SensoryFeedback {
        switch feel {
        case .lightImpact: .impact(weight: .light)
        case .success: .success
        case .error: .error
        case .selection: .selection
        case .warning: .warning
        }
    }

    /// Plays `meaning` now: for a UIKit view (the terminal's), which has no value to trigger on.
    @MainActor public static func play(_ meaning: Haptic) {
        switch meaning.feel {
        case .lightImpact: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .selection: UISelectionFeedbackGenerator().selectionChanged()
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }
}

public extension View {
    /// Plays `meaning` each time `trigger` changes.
    func haptic(_ meaning: Haptic, trigger: some Equatable) -> some View {
        sensoryFeedback(meaning.feedback, trigger: trigger)
    }

    /// Plays `meaning` as `trigger` changes from one value to the next, where `when` says so: a count of refusals that grew, not
    /// one that fell.
    func haptic<Trigger: Equatable>(_ meaning: Haptic, trigger: Trigger, when: @escaping (_ old: Trigger, _ new: Trigger) -> Bool) -> some View {
        sensoryFeedback(meaning.feedback, trigger: trigger, condition: when)
    }
}
