import SailDesign
import SwiftUI

/// A card's button: 44 tall, its fill by how much it weighs; an outlined one has no fill at rest, a hairline edge and ink words. The
/// Inbox's rows answer with the same buttons, and the phone's one full-width primary is the primary across the width (the guided
/// sign-in's Continue in browser, the welcome's). The primary is turned over to ink and pressed in `inverse-pressed`, never flare, a
/// card's lead and a screen's alike (owner, 24 Dec). Each kind means here what it means on the Mac. What it holds is tinted its ink, so
/// a ``BusyLabel``'s spinner turns in the words' own colour, on a fill or on a disabled primary's well alike. Its fill answers as the finger
/// lands and lets go over `fast`. Inside a pressable row it answers its own touch and the row shows no press. A `page`'s own button
/// (what an empty or an unread page offers, alone under its words) has its words strong and more room beside them.
public struct CardButtonStyle: ButtonStyle {
    let kind: ButtonKind
    let look: Look
    var outlined = false
    var page = false
    @Environment(\.isEnabled) private var isEnabled

    public init(kind: ButtonKind, look: Look, outlined: Bool = false, page: Bool = false) {
        self.kind = kind
        self.look = look
        self.outlined = outlined
        self.page = page
    }

    public func makeBody(configuration: Configuration) -> some View {
        FingerPress(pressed: configuration.isPressed) { shows, release in
            let shape = RoundedRectangle(cornerRadius: Look.Corner.box)
            configuration.label
                .sailText(page ? .labelStrong : .label)
                .foregroundStyle(Color(ink))
                .tint(Color(ink))
                .padding(.horizontal, page ? Look.Space.l : Look.Space.m)
                .frame(minHeight: Look.Size.bar)
                .background { shape.fill(fill(pressed: shows).map { Color($0) } ?? .clear).animation(release, value: shows) }
                .overlay {
                    if edged { shape.stroke(Color(look.separatorStrong), lineWidth: Look.hairline) }
                }
                .opacity(isEnabled || stilled ? 1 : Look.dim)
                .contentShape(shape)
        }
    }

    /// A primary that cannot be pressed is drawn as the design's disabled primary, `well-2` under `ink-3`, never a dimmed ink.
    private var stilled: Bool {
        !isEnabled && !outlined && kind == .primary
    }

    private var edged: Bool {
        outlined || kind == .secondary || kind == .destructive
    }

    private var ink: Tint {
        if outlined { return look.text }
        if stilled { return look.textTertiary }
        return switch kind {
        case .primary: Tint(look.onInverse)
        case .destructivePrimary: Tint(look.onError)
        case .destructive: Tint(look.error)
        case .secondary, .quiet: look.text
        }
    }

    private func fill(pressed: Bool) -> Tint? {
        if outlined { return pressed ? look.fillPressed : nil }
        if stilled { return look.fillWellStrong }
        return switch kind {
        case .primary: pressed ? look.inversePressed : Tint(look.inverse)
        case .destructivePrimary: Tint(pressed ? look.errorPressed : look.error)
        case .secondary: pressed ? look.fillPressed : look.fillWell
        case .quiet, .destructive: pressed ? look.fillPressed : nil
        }
    }
}
