import SailLook
import SwiftUI

extension Kit {
    /// A form's row (DESIGN-SYSTEM.md section 5, TextField): its label above (`small` 500 `ink-2`, 6 over its control), the control, and
    /// a helper line under it, or in its place why the server refused what it holds (12 error icon and `danger` words) with the remedy
    /// under that in `ink-2`. Every control of a form stands in one: a text field and a text area are one themselves; a select, a
    /// segmented value or anything else is given as `control`. Disabled, its label and helper stay readable.
    public struct FormField<Control: View>: View {
        let label: String?
        let helper: String?
        let error: String?
        let remedy: String?
        let control: Control
        @Environment(\.look) private var look

        public init(_ label: String? = nil, helper: String? = nil, error: String? = nil, remedy: String? = nil, @ViewBuilder control: () -> Control) {
            self.label = label
            self.helper = helper
            self.error = error
            self.remedy = remedy
            self.control = control()
        }

        public var body: some View {
            VStack(alignment: .leading, spacing: FieldSize.gap) {
                if let label {
                    Text(label).font(.interface(TextStyle.small.weighted(.medium))).foregroundStyle(Color(look.textSecondary))
                }
                control
                if let error {
                    Kit.InlineError(error, remedy: remedy)
                } else if let helper {
                    Text(helper).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    /// A form's section: its words as a page's section says them (``Eyebrow``) where it has any, a quiet line under them where it has
    /// one, then its fields ``FormMeasure/between`` apart.
    public struct FormSection<Fields: View>: View {
        let title: String?
        let note: String?
        let fields: Fields
        @Environment(\.look) private var look

        public init(_ title: String? = nil, note: String? = nil, @ViewBuilder fields: () -> Fields) {
            self.title = title
            self.note = note
            self.fields = fields()
        }

        public var body: some View {
            VStack(alignment: .leading, spacing: FormMeasure.underHead) {
                if title != nil || note != nil {
                    VStack(alignment: .leading, spacing: Look.Space.xs) {
                        if let title { Eyebrow(title) }
                        if let note {
                            Text(note).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: FormMeasure.between) { fields }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
        }
    }

    /// A field's words drawn still where no AppKit field stands (a sheet drawn offscreen): what it holds in the ink, else its
    /// placeholder in `ink-3`, in the field's face, at the field's place.
    struct FieldStill: View {
        let text: String
        let placeholder: String
        let font: Font
        var lines: ClosedRange<Int> = 1 ... 1
        @Environment(\.look) private var look

        var body: some View {
            Text(text.isEmpty ? placeholder : text)
                .font(font)
                .foregroundStyle(Color(text.isEmpty ? look.textTertiary : look.text))
                .lineLimit(lines)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}
