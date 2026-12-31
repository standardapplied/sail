import SailLook
import SwiftUI

extension Kit {
    /// A quiet line among a side panel's rows (DESIGN-SYSTEM.md section 6, Home: `Show N more`), a row's height, its words at the
    /// title column of a row of its `level`: `small` `ink-3`, in the danger's ink where something failed. One that acts is pressed
    /// on its words where it names no action of its own, else on its action after them (`Try again`), in `ink` with the link's
    /// underline. Its words are never cut: where they and the action do not fit on one line the words wrap, the action under them.
    /// One that stands until it is let go (``init(refused:remedy:level:identifier:dismiss:)``) has Dismiss, a quiet button of a row's
    /// size, at the end of its last line, which is what to do about it in `ink-2` where that is said.
    public struct RowNote: View {
        let words: String
        let level: Int
        let failed: Bool
        let action: String?
        let identifier: String
        let press: (() -> Void)?
        /// What to do about it, on a refusal.
        let mends: String?
        let dismiss: (() -> Void)?
        @State private var hovering = false
        @Environment(\.look) private var look

        public init(_ words: String, level: Int, failed: Bool = false, action: String? = nil, identifier: String, press: (() -> Void)? = nil) {
            self.words = words
            self.level = min(level, ListRowMeasure.levels)
            self.failed = failed
            self.action = action
            self.identifier = identifier
            self.press = press
            (mends, dismiss) = (nil, nil)
        }

        /// Why something asked of the row over it did not take, and what to do about it where that is said, until it is dismissed.
        public init(refused words: String, remedy: String? = nil, level: Int, identifier: String, dismiss: @escaping () -> Void) {
            self.words = words
            self.level = min(level, ListRowMeasure.levels)
            failed = true
            (action, press) = (nil, nil)
            self.identifier = identifier
            mends = remedy
            self.dismiss = dismiss
        }

        public var body: some View {
            HStack(spacing: ButtonSize.markGap) {
                if let dismiss {
                    refusal(dismiss)
                } else if let press, action == nil {
                    link(words, ink: hovering ? look.text : look.textTertiary, underline: false, press: press)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: ButtonSize.markGap) {
                            said.fixedSize()
                            remedy
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            said.fixedSize(horizontal: false, vertical: true)
                            remedy
                        }
                        .padding(.vertical, ListRowMeasure.twoLineTop)
                    }
                }
                if dismiss == nil { Spacer(minLength: 0) }
            }
            .font(.interface(.small))
            .padding(.leading, titleColumn)
            .padding(.trailing, ListRowMeasure.tileInset + ListRowMeasure.contentInset)
            .frame(minHeight: ListRowMeasure.oneLine)
        }

        private func refusal(_ dismiss: @escaping () -> Void) -> some View {
            let button = Kit.Button(KitWords.dismiss, kind: .quiet, size: .row, action: dismiss).fixedSize().accessibilityIdentifier("\(identifier).dismiss")
            return ViewThatFits(in: .horizontal) {
                if mends == nil {
                    HStack(spacing: ButtonSize.markGap) {
                        said.fixedSize()
                        Spacer(minLength: 0)
                        button
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    said.fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .lastTextBaseline, spacing: ButtonSize.markGap) {
                        if let mends { Text(mends).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true) }
                        Spacer(minLength: 0)
                        button
                    }
                }
                .padding(.vertical, ListRowMeasure.twoLineTop)
            }
        }

        /// Its words, found by its identifier where nothing of it is pressed (a press's link carries it then).
        private var said: some View {
            Text(words).foregroundStyle(failed ? Color(look.error) : Color(look.textTertiary)).accessibilityIdentifier(press == nil ? identifier : "")
        }

        @ViewBuilder private var remedy: some View {
            if let action, let press { link(action, ink: look.text, underline: true, press: press) }
        }

        /// Where a row of its level starts its title.
        private var titleColumn: Double {
            let row = ListRowMeasure.tileInset + ListRowMeasure.contentInset
            let glyph = ListRowMeasure.glyph + ListRowMeasure.glyphGap
            return row + Double(level) * ListRowMeasure.level + glyph
        }

        private func link(_ words: String, ink: Tint, underline: Bool, press: @escaping () -> Void) -> some View {
            SwiftUI.Button(action: press) {
                Text(words).foregroundStyle(Color(ink)).underline(underline, color: Color(look.separatorDashed)).lineLimit(1)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { hovering = $0 }
            .accessibilityIdentifier(identifier)
        }
    }

    /// A side panel's one quiet line under its title row (DESIGN-SYSTEM.md section 4, item 5: Home's `Name this company ›`): `small`
    /// `ink-2` at the content inset with a 10 chevron after it, a row's height, pulled 8 up under the title and 4 over what follows;
    /// `ink` under the pointer.
    public struct PanelLine: View {
        let words: String
        let press: () -> Void
        @State private var hovering = false
        @Environment(\.look) private var look

        public init(_ words: String, press: @escaping () -> Void) {
            self.words = words
            self.press = press
        }

        public var body: some View {
            SwiftUI.Button(action: press) {
                HStack(spacing: SectionMeasure.chevronGap) {
                    Text(words).lineLimit(1)
                    Kit.Icon(.symbol(.chevronTrailing), side: SectionMeasure.chevron)
                    Spacer(minLength: 0)
                }
                .font(.interface(.small))
                .foregroundStyle(Color(hovering ? look.text : look.textSecondary))
                .padding(.horizontal, SectionMeasure.inset)
                .frame(height: ListRowMeasure.oneLine)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .padding(.top, PanelLineMeasure.underTitle)
            .padding(.bottom, PanelLineMeasure.below)
            .accessibilityLabel(words)
        }
    }
}
