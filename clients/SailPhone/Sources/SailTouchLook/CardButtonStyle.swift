import SailDesign
import SwiftUI

/// A card's button: 44 tall, its fill by how much it weighs; an outlined one has no fill at rest, a hairline edge and ink words. The
/// Inbox's rows answer with the same buttons, and the phone's one full-width primary is its ink primary across the width (the guided
/// sign-in's Continue in browser, the welcome's). A card's lead is the ink primary, turned over to ink and pressed in `inverse-pressed`,
/// never flare (owner, 23 Dec): cards and rows stack, and a pane holds one flare fill. Each kind means here what it means on the
/// Mac, so the primary is flare and pressed in `accent-pressed`, which no card passes.
public struct CardButtonStyle: ButtonStyle {
    let kind: ButtonKind
    let look: Look
    var outlined = false
    @Environment(\.isEnabled) private var isEnabled

    public init(kind: ButtonKind, look: Look, outlined: Bool = false) {
        self.kind = kind
        self.look = look
        self.outlined = outlined
    }

    public func makeBody(configuration: Configuration) -> some View {
        let fill = fill(pressed: configuration.isPressed)
        configuration.label
            .sailText(.label)
            .foregroundStyle(Color(ink))
            .padding(.horizontal, Look.Space.m)
            .frame(minHeight: Look.Size.bar)
            .background(fill.map { Color($0) } ?? .clear, in: RoundedRectangle(cornerRadius: Look.Corner.box))
            .overlay {
                if edged { RoundedRectangle(cornerRadius: Look.Corner.box).stroke(Color(look.separatorStrong), lineWidth: Look.hairline) }
            }
            .opacity(isEnabled || stilled ? 1 : Look.dim)
            .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
    }

    /// An ink primary that cannot be pressed is drawn as the design's disabled primary, `well-2` under `ink-3`, never a dimmed ink.
    private var stilled: Bool {
        !isEnabled && !outlined && kind == .inkPrimary
    }

    private var edged: Bool {
        outlined || kind == .secondary || kind == .destructive
    }

    private var ink: Tint {
        if outlined { return look.text }
        if stilled { return look.textTertiary }
        return switch kind {
        case .inkPrimary: Tint(look.onInverse)
        case .primary: Tint(look.onAccent)
        case .destructivePrimary: Tint(look.onError)
        case .destructive: Tint(look.error)
        case .secondary, .quiet: look.text
        }
    }

    private func fill(pressed: Bool) -> Tint? {
        if outlined { return pressed ? look.fillPressed : nil }
        if stilled { return look.fillWellStrong }
        return switch kind {
        case .inkPrimary: pressed ? look.inversePressed : Tint(look.inverse)
        case .primary: Tint(pressed ? look.accentPressed : look.accent)
        case .destructivePrimary: Tint(pressed ? look.errorPressed : look.error)
        case .secondary: pressed ? look.fillPressed : look.fillWell
        case .quiet, .destructive: pressed ? look.fillPressed : nil
        }
    }
}
