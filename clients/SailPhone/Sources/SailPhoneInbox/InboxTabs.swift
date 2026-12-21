import SailPanels
import SailTouchLook
import SwiftUI

/// The lists the Inbox chooses between as underline tabs: the chosen one in full ink with a line under it, the others quiet.
struct InboxTabs: View {
    let chosen: InboxTab
    let choose: (InboxTab) -> Void
    @Environment(\.look) private var look
    @Namespace private var underline

    var body: some View {
        ScrollView(.horizontal) { tabs }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(look.separator)).frame(height: Look.hairline) }
    }

    private var tabs: some View {
        HStack(spacing: Look.Space.xl) {
            ForEach(InboxTab.allCases, id: \.self) { tab in
                Button { choose(tab) } label: {
                    Text(tab.title)
                        .sailText(.labelStrong)
                        .lineLimit(1)
                        .foregroundStyle(Color(tab == chosen ? look.text : look.textSecondary))
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if tab == chosen { Rectangle().fill(Color(look.text)).frame(height: 2).matchedGeometryEffect(id: "line", in: underline) }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == chosen ? [.isButton, .isSelected] : .isButton)
                .accessibilityIdentifier("inbox.tab.\(tab.rawValue)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Look.Space.l)
        .animation(.smooth(duration: 0.2), value: chosen)
    }
}
