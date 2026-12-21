import SailAPI
import SailTouchLook
import SwiftUI

/// The app's root: signed out, the screens' sign-in; signed in, the side column and the page it chooses. In a compact width the
/// column is a drawer over the page, opened by the hamburger at the bar's leading side and by a swipe from the leading edge; in a
/// regular width (an iPad, a folded-open phone) it is the sidebar of a split view. There is no tab bar.
public struct PhoneShell<Screens: PhoneScreens>: View {
    let model: PhoneShellModel
    let screens: Screens
    @Environment(\.horizontalSizeClass) private var sizeClass

    public init(model: PhoneShellModel, screens: Screens) {
        self.model = model
        self.screens = screens
    }

    public var body: some View {
        Group {
            if let me = model.me {
                if sizeClass == .compact {
                    CompactShell(model: model, me: me, screens: screens)
                } else {
                    RegularShell(model: model, me: me, screens: screens)
                }
            } else {
                screens.signIn(model: model)
            }
        }
        .sailLook()
    }
}

/// The page of the place chosen: its own screen at the root of a navigation stack, restarted whenever another place is chosen. The
/// menu button is in the bar whenever the side column is out of sight.
struct DetailHost<Screens: PhoneScreens>: View {
    let model: PhoneShellModel
    let me: Me
    let screens: Screens
    /// Brings the side column out, where it is not in sight: the bar's menu button.
    let menu: (@MainActor () -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        NavigationStack {
            screens.screen(for: model.selection, me: me)
                .navigationTitle(model.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if let menu {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { menu() } label: {
                                Image(systemName: "line.3.horizontal")
                            }
                            .accessibilityLabel("Open menu")
                            .accessibilityIdentifier("open-drawer")
                        }
                    }
                }
        }
        .id(model.selection)
        .background(Color(look.surface).ignoresSafeArea())
    }
}

/// A regular width: one side column, drawn once. Beside a page that is not a list with its own work (a channel, a thread, Account)
/// it is permanent; over a page that is (Inbox, Terminals), unless the window holds all three, it is out of sight and the bar's menu
/// button brings it out over the page. Moving between the two slides the same column, so its scroll position is kept.
struct RegularShell<Screens: PhoneScreens>: View {
    let model: PhoneShellModel
    let me: Me
    let screens: Screens
    /// The person brought the side column out over a page that had none beside it; it stays until a place is chosen.
    @State private var broughtOut = false
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let pinned = RegularLayout.pinsSideColumn(for: model.selection, width: width)
            let side = RegularLayout.sideWidth(window: width)
            let visible = pinned || broughtOut
            ZStack(alignment: .leading) {
                DetailHost(model: model, me: me, screens: screens, menu: pinned ? nil : { broughtOut = true })
                    .padding(.leading, pinned ? side : 0)
                    .disabled(broughtOut && !pinned)
                Color(look.scrim)
                    .opacity(visible && !pinned ? 1 : 0)
                    .ignoresSafeArea()
                    .allowsHitTesting(visible && !pinned)
                    .onTapGesture { broughtOut = false }
                    .accessibilityHidden(true)
                SideColumn(model: model, me: me) { screens.channels(model: model, me: me) }
                    .frame(width: side)
                    .overlay(alignment: .trailing) { Rectangle().fill(Color(look.separator)).frame(width: Look.hairline).ignoresSafeArea() }
                    .offset(x: visible ? 0 : -side)
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: pinned)
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: broughtOut)
        }
        .onAppear { broughtOut = model.isDrawerOpen }
        .onChange(of: model.selection) { broughtOut = false }
    }
}
