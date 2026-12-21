import SailAPI
import SailTouchLook
import SwiftUI

/// A regular width: one side column, drawn once, and the detail, a stack of pages over the page chosen. Beside a page that is not a
/// list with its own work (a channel, a thread) the column is permanent; over a page that is (Inbox, Terminals), unless the window
/// holds all three, it is out of sight and the bar's menu button brings it out over the page. Moving between the two slides the same
/// column, so its scroll position is kept. The tabs and their paths are the compact width's: the detail shows the same model.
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
            let detail = model.detail
            let pinned = RegularLayout.pinsSideColumn(for: detail.root, width: width)
            let side = RegularLayout.sideWidth(window: width)
            let visible = pinned || broughtOut
            ZStack(alignment: .leading) {
                page(detail, menu: pinned ? nil : { broughtOut = true })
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
        .onChange(of: model.detail.root) { broughtOut = false }
        .onChange(of: model.tab, initial: true) { model.settleForRegular() }
    }

    /// The page chosen as the root of its own stack, restarted whenever another is chosen.
    private func page(_ detail: (root: PhoneDestination, pushed: [PhoneDestination]), menu: (@MainActor () -> Void)?) -> some View {
        ShellStack(
            model: model, tab: model.tab, me: me, screens: screens, path: Binding(get: { model.detail.pushed }, set: { model.setPushed($0) }), title: model.title(of: detail.root),
            titleMode: .inline, menu: menu
        ) {
            RootOnTop(model: model, root: detail.root) { screens.screen(for: detail.root, me: me) }
        }
        .id(detail.root)
    }
}

/// The first page of a regular width's detail, where it is a thread, told whether it is on top; a list page (Inbox, Terminals) holds
/// its own threads beside it and is not told.
private struct RootOnTop<Page: View>: View {
    let model: PhoneShellModel
    let root: PhoneDestination
    @ViewBuilder let page: Page

    var body: some View {
        if root.thread != nil {
            page.environment(\.threadIsOnTop, model.isOnTop(root, in: model.tab))
        } else {
            page
        }
    }
}
