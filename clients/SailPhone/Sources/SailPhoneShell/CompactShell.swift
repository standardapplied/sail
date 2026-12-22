import SailAPI
import SailTouchLook
import SwiftUI
import UIKit

/// A compact width: the three tabs of the system's tab bar, each a stack of pages over its root, and the drawer laid over them from
/// the leading edge (over the tab bar too), with the page dimmed and shut to touch beneath. On a tab's root a drag that starts at the
/// leading edge and goes mostly sideways draws the drawer out, following the finger; a swipe back, a tap on the dim page or choosing a
/// place puts it away. The drag is a gesture beside the page's own (not a strip over it), so taps and scrolls along the edge reach the
/// page; over a pushed page it is off, so the edge keeps its one meaning, Back. Reduce Motion makes the drawer appear without sliding.
struct CompactShell<Screens: PhoneScreens>: View {
    let model: PhoneShellModel
    let me: Me
    let screens: Screens
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.displayScale) private var displayScale
    /// The drag in hand, held by the gesture itself so a gesture the system cancels puts it back to nothing and the drawer to rest.
    @GestureState private var pull = Pull()

    /// What a drag has done to the drawer: whether it is the drawer's (it began at the edge, or along the drawer, and went sideways) and
    /// how far it has drawn it from where it rests, in points toward its open side.
    private struct Pull: Equatable {
        var draws = false
        var offset = 0.0
    }

    /// The strip at the leading edge that a drag may start in: wide enough for a thumb, narrow enough to leave the page its edge.
    private static var edge: Double { 24 }
    private static var mostWidth: Double { 340 }
    private static var share: Double { 0.84 }

    var body: some View {
        GeometryReader { proxy in
            let width = min(Self.mostWidth, proxy.size.width * Self.share)
            let shown = fraction(width: width)
            ZStack(alignment: .leading) {
                tabs
                    .modifier(EdgeDrag(model: model, gesture: opening(width: width)))
                    .disabled(model.isDrawerOpen)
                    .accessibilityHidden(model.isDrawerOpen)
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
                    .simultaneousGesture(closing(width: width))
                    .allowsHitTesting(model.isDrawerOpen)
                    .accessibilityHidden(!model.isDrawerOpen)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { model.closeDrawer() }
            }
            .animation(reduceMotion ? nil : Self.motion, value: model.isDrawerOpen)
        }
        .onAppear { model.settleForCompact() }
    }

    private var tabs: some View {
        TabView(selection: Binding(get: { model.tab }, set: { model.selectTab($0) })) {
            ForEach(PhoneTab.allCases, id: \.self) { tab in
                Tab(value: tab) {
                    stack(of: tab)
                } label: {
                    // Outline in the tab bar, selected or not, as the Mac's rail draws these symbols; the system's selection pill tells which.
                    Label { Text(tab.title) } icon: { Image(uiImage: TabGlyph.image(tab.symbol, ink: UIColor(Color(look.text)), scale: displayScale)) }
                }
                .badge(badge(of: tab))
            }
        }
    }

    private func stack(of tab: PhoneTab) -> some View {
        ShellStack(
            model: model, tab: tab, me: me, screens: screens, path: Binding(get: { model.path(of: tab) }, set: { model.setPath($0, of: tab) }), title: tab.title,
            drawsTitle: false, menu: { model.openDrawer() }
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
        return min(1, max(0, rest + pull.offset / width))
    }

    /// Lets go of a drag: the drawer comes to rest open or away, from where the finger left it.
    private func settle(open: Bool) {
        withAnimation(reduceMotion ? nil : Self.motion) {
            model.setDrawer(open: open)
        }
    }

    private static var motion: Animation { .smooth(duration: 0.28) }

    /// A drag that starts in the edge strip and goes more across than down draws the drawer; any other is the page's.
    private func opening(width: Double) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($pull) { value, pull, _ in
                if !pull.draws, Self.opens(value) { pull.draws = true }
                if pull.draws { pull.offset = value.translation.width * sign }
            }
            .onEnded { value in
                guard Self.opens(value) else { return }
                let end = value.predictedEndTranslation.width * sign
                settle(open: (value.translation.width * sign) > width / 3 || end > width / 2)
            }
    }

    private static func opens(_ value: DragGesture.Value) -> Bool {
        value.startLocation.x <= edge && abs(value.translation.width) > abs(value.translation.height)
    }

    /// A drag along the drawer that goes more across than down, toward its edge, puts it away; one along its list is the list's.
    private func closing(width: Double) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($pull) { value, pull, _ in
                if !pull.draws, abs(value.translation.width) > abs(value.translation.height), value.translation.width * sign < 0 { pull.draws = true }
                if pull.draws { pull.offset = min(0, value.translation.width * sign) }
            }
            .onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                let end = value.predictedEndTranslation.width * sign
                settle(open: !((value.translation.width * sign) < -width / 3 || end < -width / 2))
            }
    }
}

/// The drawer's opening drag on the tabs, on only while a tab is at its root: read here, so the tabs are not drawn again by a push.
private struct EdgeDrag<Drag: Gesture>: ViewModifier {
    let model: PhoneShellModel
    let gesture: Drag

    func body(content: Content) -> some View {
        content.simultaneousGesture(gesture, including: model.canOpenDrawer ? .all : .subviews)
    }
}
