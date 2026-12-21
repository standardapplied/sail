import SailAPI
import SailTouchLook
import SwiftUI

/// A compact width: the three tabs of the system's tab bar, each a stack of pages over its root, and the drawer laid over them from
/// the leading edge (over the tab bar too), with the page dimmed and shut to touch beneath. On a tab's root a swipe from the leading
/// edge draws the drawer out, following the finger; a swipe back, a tap on the dim page or choosing a place puts it away. Over a pushed
/// page there is no such swipe, so the edge keeps its one meaning, Back. Reduce Motion makes the drawer appear without sliding.
struct CompactShell<Screens: PhoneScreens>: View {
    let model: PhoneShellModel
    let me: Me
    let screens: Screens
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    /// How far a drag has drawn the drawer from where it rests, in points toward its open side.
    @State private var drag = 0.0

    /// The strip at the leading edge that a swipe may start in: wide enough for a thumb, narrow enough to leave the page its edge.
    private static var edge: Double { 24 }
    private static var mostWidth: Double { 340 }
    private static var share: Double { 0.84 }

    var body: some View {
        GeometryReader { proxy in
            let width = min(Self.mostWidth, proxy.size.width * Self.share)
            let shown = fraction(width: width)
            ZStack(alignment: .leading) {
                tabs
                    .disabled(model.isDrawerOpen)
                    .accessibilityHidden(model.isDrawerOpen)
                if model.canOpenDrawer, !model.isDrawerOpen {
                    Color.clear
                        .frame(width: Self.edge)
                        .contentShape(Rectangle())
                        .gesture(opening(width: width))
                        .accessibilityHidden(true)
                }
                Color(look.scrim)
                    .opacity(shown)
                    .ignoresSafeArea()
                    .allowsHitTesting(model.isDrawerOpen)
                    .onTapGesture { model.closeDrawer() }
                    .accessibilityHidden(true)
                DrawerView(model: model, me: me)
                    .frame(width: width)
                    .overlay(alignment: .trailing) { Rectangle().fill(Color(look.separator)).frame(width: Look.hairline).ignoresSafeArea() }
                    .offset(x: (shown - 1) * width * sign)
                    .gesture(closing(width: width))
                    .allowsHitTesting(model.isDrawerOpen)
                    .accessibilityHidden(!model.isDrawerOpen)
                    .accessibilityAddTraits(.isModal)
            }
            .animation(reduceMotion ? nil : Self.motion, value: model.isDrawerOpen)
        }
    }

    private var tabs: some View {
        TabView(selection: Binding(get: { model.tab }, set: { model.selectTab($0) })) {
            ForEach(PhoneTab.allCases, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.symbol.rawValue, value: tab) { stack(of: tab) }
                    .badge(badge(of: tab))
            }
        }
    }

    private func stack(of tab: PhoneTab) -> some View {
        ShellStack(
            model: model, tab: tab, me: me, screens: screens, path: Binding(get: { model.path(of: tab) }, set: { model.setPath($0, of: tab) }), title: tab.title,
            titleMode: .large, menu: { model.openDrawer() }
        ) {
            screens.screen(for: tab.root, me: me)
        }
    }

    /// What the tab bar counts: what needs the person, on the Inbox. The system's tab badge is its own red whatever the tint, so it
    /// stands for the one flare fill (the Inbox's); the Terminals' quiet ink badge is not drawable there, so Terminals has none.
    private func badge(of tab: PhoneTab) -> Int {
        tab == .inbox ? me.inboxNeedsYou ?? 0 : 0
    }

    /// 1 toward the right in a left-to-right layout, -1 in a right-to-left: the drawer's side.
    private var sign: Double {
        direction == .rightToLeft ? -1 : 1
    }

    /// How much of the drawer is out, from 0 (away) to 1 (open), where a drag has drawn it.
    private func fraction(width: Double) -> Double {
        let rest = model.isDrawerOpen ? 1.0 : 0.0
        return min(1, max(0, rest + drag / width))
    }

    /// Lets go of a drag: the drawer comes to rest open or away, from where the finger left it.
    private func settle(open: Bool) {
        withAnimation(reduceMotion ? nil : Self.motion) {
            drag = 0
            model.setDrawer(open: open)
        }
    }

    private static var motion: Animation { .smooth(duration: 0.28) }

    private func opening(width: Double) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { drag = $0.translation.width * sign }
            .onEnded { value in
                let end = value.predictedEndTranslation.width * sign
                settle(open: (value.translation.width * sign) > width / 3 || end > width / 2)
            }
    }

    private func closing(width: Double) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { drag = min(0, $0.translation.width * sign) }
            .onEnded { value in
                let end = value.predictedEndTranslation.width * sign
                settle(open: !((value.translation.width * sign) < -width / 3 || end < -width / 2))
            }
    }
}
