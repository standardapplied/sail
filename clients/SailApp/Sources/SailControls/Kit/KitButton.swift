import SailLook
import SwiftUI

extension Kit {
    /// The one button (DESIGN-SYSTEM.md section 5, Button): its label in `label` 500 at every size, an optional leading icon (14,
    /// 6 before the label), an optional shortcut hint (`key`, at 70% of the label's ink, 8 after) or chevron (11); busy, a spinner in
    /// the icon's place with its width held. Return triggers the view's primary and Escape its cancel through `role`.
    public struct Button: View {
        public enum Role {
            case plain, primaryAction, cancel
        }

        let title: String
        let kind: ButtonKind
        let size: ButtonSize
        let icon: KitIcon?
        let shortcut: String?
        let chevron: Bool
        let busy: Bool
        let on: Bool
        let role: Role
        let action: () -> Void
        @Environment(\.mono) private var mono

        /// `on`: its menu or popover is open (a quiet button's `selected` fill).
        public init(
            _ title: String, kind: ButtonKind = .secondary, size: ButtonSize = .regular, icon: KitIcon? = nil, shortcut: String? = nil, chevron: Bool = false,
            busy: Bool = false, on: Bool = false, role: Role = .plain, action: @escaping () -> Void
        ) {
            self.title = title
            self.kind = kind
            self.size = size
            self.icon = icon
            self.shortcut = shortcut
            self.chevron = chevron
            self.busy = busy
            self.on = on
            self.role = role
            self.action = action
        }

        public var body: some View {
            let button = SwiftUI.Button(action: action) {
                HStack(spacing: 0) {
                    lead
                    Text(title)
                    if let shortcut {
                        Text(shortcut).font(mono.key).opacity(ButtonSize.hintOpacity).padding(.leading, ButtonSize.hintGap)
                    } else if chevron {
                        Kit.Icon(.symbol(.chevronDown), side: ButtonSize.chevron).padding(.leading, ButtonSize.markGap)
                    }
                }
            }
            .buttonStyle(SailButtonStyle(kind, size: size, busy: busy, on: on))
            .accessibilityLabel(title)
            switch role {
            case .plain: button
            case .primaryAction: button.keyboardShortcut(.defaultAction)
            case .cancel: button.keyboardShortcut(.cancelAction)
            }
        }

        @ViewBuilder private var lead: some View {
            if busy {
                Kit.BusyMark(instead: icon).padding(.trailing, ButtonSize.markGap)
            } else if let icon {
                Kit.Icon(icon, side: ButtonSize.mark).padding(.trailing, ButtonSize.markGap)
            }
        }
    }
}

/// The one button's paint as SwiftUI draws it, the style ``Kit/Button`` wears and a screen's plain `Button` may: `kind`'s paint in
/// each state (``ButtonPaint``), `size`'s height, padding and label, at a control's corner; the focus ring for the keys; a hover's
/// fill and edge leaving over `Look.Timing.fade`, its label's ink changing at once.
public struct SailButtonStyle: ButtonStyle {
    let kind: ButtonKind
    let size: ButtonSize
    let busy: Bool
    let on: Bool

    public init(_ kind: ButtonKind, size: ButtonSize = .small, busy: Bool = false, on: Bool = false) {
        self.kind = kind
        self.size = size
        self.busy = busy
        self.on = on
    }

    public func makeBody(configuration: Configuration) -> some View {
        Painted(label: configuration.label, kind: kind, size: size, pressed: configuration.isPressed, busy: busy, on: on)
    }

    private struct Painted<Label: View>: View {
        let label: Label
        let kind: ButtonKind
        let size: ButtonSize
        let pressed: Bool
        let busy: Bool
        let on: Bool
        @Environment(\.look) private var look
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.kitShows) private var shows
        @State private var hovering = false

        var body: some View {
            let state = ButtonState(enabled: enabled, hovered: hovering || shows.hovered, pressed: pressed || shows.pressed, focused: focused || shows.focused, busy: busy, on: on)
            let paint = ButtonPaint(kind, state, look: look)
            let box = RoundedRectangle(cornerRadius: size.radius)
            label
                .font(.interface(size.label))
                .foregroundStyle(Color(paint.label))
                .lineLimit(1)
                .padding(.horizontal, size.padding)
                .frame(height: size.height)
                .background(box.fill(paint.fill.map { Color($0) } ?? .clear).animation(KitMotion.leaving(hovering || pressed), value: hovering || pressed))
                .overlay(
                    box.strokeBorder(paint.edge.map { Color($0) } ?? .clear, lineWidth: Look.hairline)
                        .animation(KitMotion.leaving(hovering || pressed), value: hovering || pressed)
                )
                .contentShape(box)
                .opacity(paint.opacity)
                .focusRing(paint.halo != nil, radius: size.radius)
                .onHover { hovering = $0 }
        }
    }
}
