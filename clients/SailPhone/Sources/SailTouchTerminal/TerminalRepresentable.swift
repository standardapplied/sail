import SailRenderer
import SailSurface
import SailTerminal
import SwiftUI

/// The terminal view in SwiftUI: made once by the screen's handle, which draws and types into a link and is let go of with the
/// screen. Where the view cannot be made the page is its ground alone.
struct TerminalRepresentable: UIViewRepresentable {
    let link: any TerminalLink
    let fonts: Result<TerminalFonts, any Error>
    let handle: TerminalHandle
    let gate: FirstShowGate
    let points: Double
    let takesKeys: Bool
    let onEvent: @MainActor (SessionEvent) -> Void
    let confirmPaste: @MainActor (PasteQuestion, @escaping @MainActor (Bool) -> Void) -> Void
    let onFontSize: @MainActor (Double) -> Void

    func makeUIView(context _: Context) -> UIView {
        guard let view = handle.terminal(fonts: fonts, points: points) else { return UIView() }
        view.onFontSize = onFontSize
        return view
    }

    func updateUIView(_ view: UIView, context _: Context) {
        guard let view = view as? TerminalView else { return }
        view.inert = !takesKeys
        view.confirmPaste = confirmPaste
        view.onEvent = onEvent
        view.decide(gate)
        view.onFontSize = onFontSize
        view.setFontSize(points)
        if view.link !== link { view.attach(link) }
    }

    static func dismantleUIView(_ view: UIView, coordinator _: ()) {
        (view as? TerminalView)?.detach()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView _: UIView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 480))
    }
}
