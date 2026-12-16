import SailLook
import SwiftUI

extension Kit {
    /// An action offered as an icon alone (DESIGN-SYSTEM.md section 5, IconButton): one icon in a square tile, `ink-2` at rest, the
    /// tile's fills under the pointer and pressed, `selected` while `on` (its drawer or menu open, the rail's destination chosen);
    /// always named by its tooltip, with its shortcut, which opens beside a rail item; where it is off, dimmed, its reason its tooltip.
    public struct IconButton: View {
        public enum Size {
            /// 20, its icon 14: inside a row.
            case row
            /// 28, its icon 16: a header, a panel, the composer.
            case bar
            /// 32, its symbol 17: the rail, its tooltip to the trailing side.
            case rail

            var measure: (side: Double, icon: Double) {
                switch self {
                case .row: ButtonSize.iconRow
                case .bar: ButtonSize.iconBar
                case .rail: ButtonSize.iconRail
                }
            }
        }

        let icon: KitIcon
        let tip: String
        let shortcut: String?
        let size: Size
        let on: Bool
        let offBecause: String?
        let action: () -> Void

        public init(_ icon: KitIcon, tip: String, shortcut: String? = nil, size: Size = .bar, on: Bool = false, offBecause: String? = nil, action: @escaping () -> Void) {
            self.icon = icon
            self.tip = tip
            self.shortcut = shortcut
            self.size = size
            self.on = on
            self.offBecause = offBecause
            self.action = action
        }

        public var body: some View {
            SwiftUI.Button(action: action) {
                Kit.Icon(icon, side: size.measure.icon).frame(width: size.measure.side, height: size.measure.side)
            }
            .buttonStyle(TileStyle(chosen: on))
            .disabled(offBecause != nil)
            .tip(offBecause ?? tip, key: offBecause == nil ? shortcut : nil, beside: size == .rail)
            .accessibilityLabel(tip)
            .accessibilityHint(offBecause ?? "")
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}
