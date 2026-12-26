import SailAPI
import SailTouchLook
import SwiftUI

/// A regular width: one side column, drawn once, and the page of the tab shown. Beside a page that is not a list with its own work (a
/// channel, a thread) the column is permanent; over a page that is (Inbox, Terminals), unless the window holds all three, it is out
/// of sight and the bar's menu button brings it out over the page. Moving between the two slides the same column, so its scroll
/// position is kept.
///
/// The tabs and their paths are the compact width's. A list with room for two shows the first page of its tab's path beside it, with
/// what is pushed over that page drawn in the same detail (its Back goes to the first page, the list stays); a list with room for
/// one is the root of its stack and the whole path is pushed over it, as in a compact width.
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
            let pinned = RegularLayout.pinsSideColumn(for: model.pinning, width: width)
            let side = RegularLayout.sideWidth(window: width)
            let visible = pinned || broughtOut
            ZStack(alignment: .leading) {
                page(width: width - (pinned ? side : 0), menu: pinned ? nil : { broughtOut = true })
                    .padding(.leading, pinned ? side : 0)
                    .disabled(broughtOut && !pinned)
                SideScrim(opacity: visible && !pinned ? 1 : 0, isUp: visible && !pinned) { broughtOut = false }
                SideColumn(model: model, me: me, close: pinned ? nil : { broughtOut = false }) { screens.channels(model: model, me: me) }
                    .frame(width: side)
                    .overlay(alignment: .trailing) { Rectangle().fill(Color(look.separator)).frame(width: Look.hairline).ignoresSafeArea() }
                    .offset(x: visible ? 0 : -side)
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: pinned)
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: broughtOut)
        }
        .onAppear {
            // The drawer a compact width had out is the side column's to bring out here, and is not out again on the way back.
            broughtOut = model.isDrawerOpen
            model.closeDrawer()
        }
        .onChange(of: model.pinning) { broughtOut = false }
        .onChange(of: model.tab, initial: true) { model.settleForRegular() }
    }

    @ViewBuilder
    private func page(width: Double, menu: (@MainActor () -> Void)?) -> some View {
        let tab = model.tab
        switch tab {
        case .home:
            detail(of: tab, root: model.firstPage, menu: menu)
                .id(model.firstPage)
        case .search:
            // Search keeps its results and what they open in its one stack, as a compact width's tab does.
            list(of: tab, menu: menu, beside: false)
        case .inbox, .terminals:
            // One arrangement for both widths of page, so the list is the same view (and its feed the same feed) as the page crosses the
            // fold: beside a page it has the left half, alone it has all of it.
            let split = PageSplit.splits(width: width)
            HStack(spacing: 0) {
                list(of: tab, menu: menu, beside: split)
                    .frame(width: split ? PageSplit.listWidth(page: width) : width)
                if split {
                    Rectangle().fill(Color(look.separator)).frame(width: Look.hairline).ignoresSafeArea()
                    detail(of: tab, root: model.firstPage, menu: nil)
                        .id(model.firstPage)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    /// The tab's list: the root of a stack of its own beside a page, or of the one stack a narrow page pushes over.
    private func list(of tab: PhoneTab, menu: (@MainActor () -> Void)?, beside: Bool) -> some View {
        ShellStack(
            model: model, tab: tab, me: me, screens: screens,
            path: beside ? .constant([]) : Binding(get: { model.path(of: tab) }, set: { model.setPath($0, of: tab) }), title: tab.title,
            drawsTitle: false, menu: menu
        ) {
            screens.screen(for: tab.root, me: me).environment(\.listHasPageBeside, beside)
        }
    }

    /// The first page of the tab's path as the root of a stack, what is pushed over it above, or what the tab says while it has none.
    @ViewBuilder
    private func detail(of tab: PhoneTab, root: PhoneDestination?, menu: (@MainActor () -> Void)?) -> some View {
        ShellStack(
            model: model, tab: tab, me: me, screens: screens, path: Binding(get: { model.pushedOverFirst }, set: { model.setPushedOverFirst($0) }),
            title: root.map { model.title(of: $0) } ?? "", drawsTitle: true, menu: menu
        ) {
            if let root {
                RootOnTop(model: model, tab: tab, root: root) { screens.screen(for: root, me: me) }
            } else {
                screens.empty(for: tab)
            }
        }
    }
}

/// The first page of a tab's path, drawn as a detail root, told whether it is on top: it is the page of its path like any other.
private struct RootOnTop<Page: View>: View {
    let model: PhoneShellModel
    let tab: PhoneTab
    let root: PhoneDestination
    @ViewBuilder let page: Page

    var body: some View {
        page.environment(\.threadIsOnTop, model.isOnTop(root, in: tab))
    }
}
