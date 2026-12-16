import SailLook
import SwiftUI

extension Kit {
    /// The main surface's one header row (DESIGN-SYSTEM.md section 4, item 6): 44 tall on `main` with the hairline along its foot,
    /// `lead` saying the place from the main surface's content inset (20), `trail` its controls ending 8 in from its trailing edge, a
    /// group's 16 between them; the place gives way first. Never a second toolbar under it.
    public struct HeaderBar<Lead: View, Trail: View>: View {
        let lead: Lead
        let trail: Trail
        @Environment(\.look) private var look

        public init(@ViewBuilder lead: () -> Lead, @ViewBuilder trail: () -> Trail) {
            self.lead = lead()
            self.trail = trail()
        }

        public var body: some View {
            HStack(spacing: HeaderMeasure.gap) {
                lead.frame(maxWidth: .infinity, alignment: .leading).layoutPriority(0)
                HStack(spacing: HeaderMeasure.controlGap) { trail }.fixedSize().layoutPriority(1)
            }
            .padding(.leading, HeaderMeasure.leading)
            .padding(.trailing, HeaderMeasure.trailing)
            .frame(maxWidth: .infinity, minHeight: HeaderMeasure.height, maxHeight: HeaderMeasure.height)
            .background(Color(look.surface))
            .overlay(alignment: .bottom) { Hairline(.across) }
        }
    }

    /// A place's name as the header says it (DESIGN-SYSTEM.md section 4, item 6): its state's glyph (its column kept where it has none,
    /// so the title stands where it always does); its channel as a quiet small button that goes to the channel's page, then `›`;
    /// its title in `heading` `ink`; its quiet secondary line in `small` `ink-3`; a mark after them with its words on hover (a
    /// restricted thread's lock). The secondary line gives way first, then the channel, then the title, each cut at its end and said
    /// whole on hover while cut.
    public struct PlaceLine: View {
        /// The channel's quiet button: its words, what VoiceOver and the drive find it by, and where it goes.
        public struct Crumb {
            let title: String
            let identifier: String
            let press: () -> Void

            public init(_ title: String, identifier: String, press: @escaping () -> Void) {
                self.title = title
                self.identifier = identifier
                self.press = press
            }
        }

        let glyph: RowGlyph
        let crumb: Crumb?
        let title: String
        let detail: String
        let mark: (icon: KitIcon, tip: String)?
        @Environment(\.look) private var look

        public init(glyph: RowGlyph = .none, crumb: Crumb? = nil, title: String, detail: String = "", mark: (icon: KitIcon, tip: String)? = nil) {
            self.glyph = glyph
            self.crumb = crumb
            self.title = title
            self.detail = detail
            self.mark = mark
        }

        public var body: some View {
            HStack(spacing: 0) {
                glyphView.padding(.trailing, HeaderMeasure.glyphGap)
                if let crumb {
                    Kit.Button(crumb.title, kind: .quiet, size: .small, action: crumb.press)
                        .accessibilityIdentifier(crumb.identifier)
                        .layoutPriority(1)
                    Text(ShellWords.between)
                        .font(.interface(.label))
                        .foregroundStyle(Color(look.textTertiary))
                        .padding(.leading, HeaderMeasure.beforeBetween)
                        .padding(.trailing, HeaderMeasure.afterBetween)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                CutText(title, font: .interface(.labelStrong), ink: look.text, fills: false)
                    .layoutPriority(2)
                    .accessibilityAddTraits(.isHeader)
                if !detail.isEmpty {
                    CutText(detail, font: .interface(.small), ink: look.textTertiary, fills: false)
                        .padding(.leading, HeaderMeasure.detailGap)
                }
                if let mark {
                    Kit.Icon(mark.icon, side: ButtonSize.mark)
                        .foregroundStyle(Color(look.textTertiary))
                        .padding(.leading, HeaderMeasure.markGap)
                        .tip(mark.tip)
                        .accessibilityLabel(mark.tip)
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .accessibilityElement(children: .contain)
        }

        @ViewBuilder private var glyphView: some View {
            Group {
                switch glyph {
                case .none: Color.clear
                case let .status(status, said): Kit.StatusGlyph(status, said: said)
                case let .icon(icon): Kit.Icon(icon, side: ListRowMeasure.glyph).foregroundStyle(Color(look.textSecondary))
                }
            }
            .frame(width: ListRowMeasure.glyph, height: ListRowMeasure.glyph)
        }
    }
}
