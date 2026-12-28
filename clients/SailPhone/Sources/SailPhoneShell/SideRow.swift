import SailTouchLook
import SwiftUI

/// One row of the side column or the drawer: a symbol, its words (with a quiet line under them where it has one) and what trails
/// them, 44 points tall at the least, the chosen one on the chosen fill; its words strong while it holds something unread, which
/// VoiceOver says.
struct SideRow<Leading: View, Trailing: View>: View {
    let title: String
    let subtitle: String?
    let isSelected: Bool
    let isUnread: Bool
    let identifier: String
    let action: () -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    @Environment(\.look) private var look

    init(
        _ title: String, subtitle: String? = nil, isSelected: Bool, isUnread: Bool = false, identifier: String, action: @escaping () -> Void,
        @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.isSelected = isSelected
        self.isUnread = isUnread
        self.identifier = identifier
        self.action = action
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.m) {
                leading
                    .frame(width: Look.Size.tileM)
                    .foregroundStyle(Color(isSelected ? look.text : look.textSecondary))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .sailText(isSelected || isUnread ? .labelStrong : .label)
                        .foregroundStyle(Color(look.text))
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .sailText(.small)
                            .foregroundStyle(Color(look.textSecondary))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: Look.Space.s)
                trailing
            }
            .padding(.horizontal, Look.Space.m)
            .padding(.vertical, subtitle == nil ? 0 : Look.Space.xs)
            .frame(minHeight: Look.Size.bar)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Color(look.fillChosen) : .clear, in: RoundedRectangle(cornerRadius: Look.Corner.box))
            .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
        }
        .buttonStyle(SidePressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(isUnread ? NeedsYouWords.unread : "")
        .accessibilityIdentifier(identifier)
    }
}

/// A symbol as a row draws it: the design's own SF Symbol at the rail's size and weight.
struct RowSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .sailSymbol(TouchIcon.row, weight: .medium)
            .imageScale(.medium)
    }
}
