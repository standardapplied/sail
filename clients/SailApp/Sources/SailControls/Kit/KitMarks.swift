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

    /// A rail badge (DESIGN-SYSTEM.md section 5, Badge and Count): a capsule at least 16 square, 4 either side of its count, the count
    /// in `rail-label`, cut out of the chrome by a 2 pt ring of it; `99+` past 99, hidden at nought. The Inbox's is on the accent,
    /// its count `on-accent`; `quiet`, the Terminals', is turned over to ink (`inverse`, its count `on-inverse`), as the rail holds
    /// one flare fill and that is the Inbox's.
    public struct Badge: View {
        let count: Int
        let quiet: Bool
        @Environment(\.look) private var look

        public init(_ count: Int, quiet: Bool = false) {
            self.count = count
            self.quiet = quiet
        }

        public static func said(_ count: Int) -> String {
            count > BadgeMeasure.most ? "\(BadgeMeasure.most)+" : "\(count)"
        }

        public var body: some View {
            if count > 0 {
                Text(Self.said(count))
                    .font(.digits(.railLabel))
                    .foregroundStyle(Color(quiet ? look.onInverse : look.onAccent))
                    .padding(.horizontal, BadgeMeasure.side)
                    .frame(minWidth: BadgeMeasure.least, minHeight: BadgeMeasure.least, maxHeight: BadgeMeasure.least)
                    .background(Capsule().fill(Color(quiet ? look.inverse : look.accent)))
                    .background(Capsule().stroke(Color(look.chrome), lineWidth: 2 * BadgeMeasure.ring))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
    }

    /// A state's glyph (DESIGN-SYSTEM.md section 5, StatusGlyph), drawn by the one `Draw.status`: 16 pt, in `ink-2`, `Needs you` in
    /// the accent, `Failed` in the danger, what waits on you in `ink`; working turns once in `Look.Timing.glyphTurn` while it can be
    /// seen, still where motion is reduced, on a layer of its own (``StatusGlyphView``), so a turning glyph costs the main thread
    /// nothing. Where it stands alone its word is its tooltip and is spoken with its row.
    public struct StatusGlyph: View {
        let glyph: SailDesign.StatusGlyph
        let said: String
        let ink: Tint?
        @Environment(\.look) private var look
        @Environment(\.drawsOffscreen) private var offscreen

        public init(_ glyph: SailDesign.StatusGlyph, said: String, ink: Tint? = nil) {
            self.glyph = glyph
            self.said = said
            self.ink = ink
        }

        public var body: some View {
            Group {
                if glyph.turns, ink == nil, !offscreen {
                    Turning(status: Status(glyph, said: said), look: look)
                } else {
                    GlyphView(glyph, side: SailDesign.StatusGlyph.side, ink: ink).tip(said)
                }
            }
            .frame(width: SailDesign.StatusGlyph.side, height: SailDesign.StatusGlyph.side)
            .accessibilityLabel(said)
        }

        private struct Turning: NSViewRepresentable {
            let status: Status
            let look: Look

            func makeNSView(context _: Context) -> StatusGlyphView {
                StatusGlyphView(status, named: nil, look: look)
            }

            func updateNSView(_ view: StatusGlyphView, context _: Context) {
                view.status = status
                view.look = look
            }
        }
    }
}

public extension View {
    /// A rail badge on this icon's tile (``Kit/Badge``), where ``BadgePlace`` puts it; nothing at nought. `quiet`: the Terminals'.
    func kitBadge(_ count: Int, quiet: Bool = false) -> some View {
        overlay(alignment: .topTrailing) {
            Kit.Badge(count, quiet: quiet)
                .alignmentGuide(.trailing) { $0[.leading] + BadgePlace.fromTrailing }
                .alignmentGuide(.top) { $0[.top] + BadgePlace.over }
                .allowsHitTesting(false)
        }
    }
}

/// A rail badge's measures: least side 16, 4 either side of the count, the chrome's ring 2, the most it counts before `99+`.
public enum BadgeMeasure {
    public static let least = 16.0, side = Look.Space.xs, ring = 2.0, most = 99
}
