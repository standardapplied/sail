import SailLook
import SwiftUI

public extension View {
    /// What the view is, said on hover by the app's one tooltip (DESIGN-SYSTEM.md section 5, Tooltip; the card every view's
    /// ``AppKit/NSView/tip`` shows): `key` after the words in mono at 60%, the card `beside` the view to its trailing side (a rail
    /// item's) rather than under it; nil says nothing. VoiceOver reads it as help. SwiftUI's own `.help` is never used: it is the
    /// system's tooltip. Drawn offscreen, where no AppKit view stands, it is nothing.
    func tip(_ words: String?, key: String? = nil, beside: Bool = false) -> some View {
        modifier(Tipped(words: words, key: key, beside: beside))
    }
}

/// A view and its tooltip's anchor behind it, told by SwiftUI's hover whether the pointer is over the view.
private struct Tipped: ViewModifier {
    let words: String?
    let key: String?
    let beside: Bool
    @State private var over = false
    @Environment(\.drawsOffscreen) private var offscreen

    func body(content: Content) -> some View {
        if offscreen {
            content
        } else {
            content
                .background(Anchor(words: words, key: key, beside: beside, over: over))
                .onHover { over = $0 }
        }
    }

    private struct Anchor: NSViewRepresentable {
        let words: String?
        let key: String?
        let beside: Bool
        let over: Bool

        func makeNSView(context _: Context) -> TipAnchor {
            TipAnchor()
        }

        func updateNSView(_ anchor: TipAnchor, context _: Context) {
            anchor.tell(words, key: key, beside: beside, over: over)
        }
    }
}
