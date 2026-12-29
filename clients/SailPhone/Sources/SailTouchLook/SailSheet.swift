import SailDesign
import SwiftUI

/// How tall a sheet stands (DESIGN-SYSTEM.md section 3.7, Sheets): fitted to what it holds, or half the screen and drawn up to all
/// of it. No sheet names a detent of its own.
public enum SailSheetSize: Equatable, Sendable {
    /// As tall as what it holds and no taller; `first` is its height before it is measured.
    case fitted(first: Double)
    /// Half the screen, drawn up to all of it: a list to pick from, a page to read.
    case tall

    /// The system's detents a tall sheet stops at.
    static let stops: Set<PresentationDetent> = [.medium, .large]
}

public extension View {
    /// Dresses a sheet's content as every sheet on the phone: its height (``SailSheetSize``), the drag indicator (none where
    /// `grabber` is false: a sheet that is not put away by a drag), and the lifted paper as its ground. Its corner, and its coming and
    /// going, stay the system's.
    func sailSheet(_ size: SailSheetSize, grabber: Bool = true) -> some View {
        modifier(SailSheet(size: size, detent: nil, grabber: grabber))
    }

    /// A tall sheet (``SailSheetSize/tall``) whose stop is told to and set by `detent`: one that opens itself full height as its
    /// field takes the keyboard.
    func sailSheet(detent: Binding<PresentationDetent>, grabber: Bool = true) -> some View {
        modifier(SailSheet(size: .tall, detent: detent, grabber: grabber))
    }

    /// A sheet as tall as what it holds and no taller: `first` before it is measured, so its first frame stands about where the
    /// measured one does; the measure taken at once as it shows, then settled to each new height (a refusal said, a step changed),
    /// at once under Reduce Motion. ``sailSheet(_:grabber:)`` gives a fitted sheet this and the rest of its dress.
    func fittedSheet(first: Double) -> some View {
        modifier(FittedSheet(height: first))
    }
}

private struct SailSheet: ViewModifier {
    let size: SailSheetSize
    let detent: Binding<PresentationDetent>?
    let grabber: Bool
    @Environment(\.look) private var look

    func body(content: Content) -> some View {
        sized(content)
            .presentationDragIndicator(grabber ? .visible : .hidden)
            .presentationBackground(Color(look.surface))
    }

    @ViewBuilder
    private func sized(_ content: Content) -> some View {
        switch size {
        case let .fitted(first): content.fittedSheet(first: first)
        case .tall:
            if let detent {
                content.presentationDetents(SailSheetSize.stops, selection: detent)
            } else {
                content.presentationDetents(SailSheetSize.stops)
            }
        }
    }
}

private struct FittedSheet: ViewModifier {
    @State var height: Double
    @State private var measured = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: Double.self) { $0.size.height } action: { tall in fit(tall) }
            .presentationDetents([.height(height)])
    }

    private func fit(_ tall: Double) {
        guard measured else {
            measured = true
            height = tall
            return
        }
        TouchMotion.settled(reduced: reduced) { height = tall }
    }
}
