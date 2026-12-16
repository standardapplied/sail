import SailLook
import SwiftUI

extension Kit {
    /// A count (DESIGN-SYSTEM.md section 5, Badge and Count): a plain number in `small` tabular digits, `ink-3`, `ink-2` on a chosen
    /// row. No capsule.
    public struct Count: View {
        let count: Int
        let selected: Bool
        @Environment(\.look) private var look

        public init(_ count: Int, selected: Bool = false) {
            self.count = count
            self.selected = selected
        }

        public var body: some View {
            Text("\(count)").font(.digits(.small)).foregroundStyle(Color(selected ? look.textSecondary : look.textTertiary))
        }
    }

    /// The rail's Inbox badge, and nowhere else: a capsule at least 16 square, 4 either side of its count, on the accent, the count in
    /// `rail-label` `on-accent`, cut out of the chrome by a 2 pt ring of it; `99+` past 99, hidden at nought.
    public struct Badge: View {
        let count: Int
        @Environment(\.look) private var look

        public init(_ count: Int) {
            self.count = count
        }

        public static func said(_ count: Int) -> String {
            count > BadgeMeasure.most ? "\(BadgeMeasure.most)+" : "\(count)"
        }

        public var body: some View {
            if count > 0 {
                Text(Self.said(count))
                    .font(.digits(.railLabel))
                    .foregroundStyle(Color(look.onAccent))
                    .padding(.horizontal, BadgeMeasure.side)
                    .frame(minWidth: BadgeMeasure.least, minHeight: BadgeMeasure.least, maxHeight: BadgeMeasure.least)
                    .background(Capsule().fill(Color(look.accent)))
                    .background(Capsule().stroke(Color(look.chrome), lineWidth: 2 * BadgeMeasure.ring))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
    }

    /// A state's glyph (DESIGN-SYSTEM.md section 5, StatusGlyph), drawn by the one `Draw.status`: 16 pt, in `ink-2`, `Needs you` in
    /// the accent, `Failed` in the danger, what waits on you in `ink`; working turns once in `Look.Timing.glyphTurn` while it shows,
    /// still where motion is reduced. Where it stands alone its word is its tooltip and is spoken with its row.
    public struct StatusGlyph: View {
        let glyph: SailDesign.StatusGlyph
        let said: String
        let ink: Tint?
        @State private var turned = false
        @Environment(\.accessibilityReduceMotion) private var reduced

        public init(_ glyph: SailDesign.StatusGlyph, said: String, ink: Tint? = nil) {
            self.glyph = glyph
            self.said = said
            self.ink = ink
        }

        public var body: some View {
            GlyphView(glyph, side: SailDesign.StatusGlyph.side, ink: ink)
                .rotationEffect(.degrees(turned ? 360 : 0))
                .animation(glyph == .working && !reduced ? .linear(duration: Look.Timing.glyphTurn).repeatForever(autoreverses: false) : nil, value: turned)
                .onAppear { turned = glyph == .working && !reduced }
                .onDisappear { turned = false }
                .tip(said)
                .accessibilityLabel(said)
        }
    }
}

/// The Inbox badge's measures: least side 16, 4 either side of the count, the chrome's ring 2, the most it counts before `99+`.
public enum BadgeMeasure {
    public static let least = 16.0, side = Look.Space.xs, ring = 2.0, most = 99
}
