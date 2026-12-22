import SailAPI
import SailTouchLook
import SwiftUI
import UIKit

/// A compact width: the three tabs of the system's tab bar, each a stack of pages over its root, and the drawer beside them. The page,
/// tab bar and all, is one sheet that the drawer pushes aside: opening, the page slides toward the trailing side by the drawer's
/// width and the drawer comes in with it from the leading edge, so a sliver of the page stays in sight, dimmed a little as the drawer
/// comes out and shut to touch. On a tab's root a pan that starts anywhere and goes clearly sideways toward the trailing side draws
/// the drawer out, one point to one of the finger; a pan back, starting on the drawer or the sliver, puts it away, and so do a tap on
/// the sliver, choosing a place and VoiceOver's escape. Let go, it comes to rest open or shut by where it is and how fast the finger
/// went, and a finger can take it again mid-way. A vertical scroll is never the drawer's, and over a pushed page the pan is off, so
/// the edge keeps its one meaning, Back. Reduce Motion puts the drawer and the page in place at once, with no slide.
struct CompactShell<Screens: PhoneScreens>: View {
    let model: PhoneShellModel
    let me: Me
    let screens: Screens
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.displayScale) private var displayScale
    @State private var motion = DrawerMotion()

    var body: some View {
        GeometryReader { proxy in
            let slide = DrawerSlide(width: DrawerSlide.width(in: proxy.size.width))
            ZStack(alignment: .leading) {
                DrawerView(model: model, me: me)
                    .frame(width: slide.width)
                    .overlay(alignment: .trailing) { Rectangle().fill(Color(look.separator)).frame(width: Look.hairline).ignoresSafeArea() }
                    .modifier(Open(model: model, isDrawer: true))
                    .modifier(Slid(motion: motion, travel: slide.width * sign, from: -1))
                tabs
                    .modifier(Open(model: model, isDrawer: false))
                    .overlay { Shade(motion: motion) { model.closeDrawer() } }
                    .modifier(Slid(motion: motion, travel: slide.width * sign, from: 0))
            }
            .gesture(DrawerPan(model: model, motion: motion, slide: slide, sign: sign, reduceMotion: reduceMotion))
            .modifier(Follows(model: model, motion: motion, reduceMotion: reduceMotion))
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
}

/// Moves what it is on by the drawer's progress, `from` its place at rest shut (the page 0, the drawer a width before it): read here,
/// so a frame of the slide draws nothing again but the move.
private struct Slid: ViewModifier {
    let motion: DrawerMotion
    let travel: Double
    let from: Double

    func body(content: Content) -> some View {
        content.offset(x: (motion.progress + from) * travel)
    }
}

/// The page's dim as the drawer comes out, half the scrim's at most: a page set back, not put out. While the drawer is out at all
/// it takes every touch of the page, a tap putting the drawer away.
private struct Shade: View {
    let motion: DrawerMotion
    let close: @MainActor () -> Void

    var body: some View {
        SideScrim(opacity: motion.progress / 2, isUp: motion.progress > 0, close: close)
    }
}

/// The drawer to touch and VoiceOver only while it is open, the page only while it is not: read here, so the tabs are not drawn
/// again as it opens.
private struct Open: ViewModifier {
    let model: PhoneShellModel
    let isDrawer: Bool

    func body(content: Content) -> some View {
        if isDrawer {
            content
                .allowsHitTesting(model.isDrawerOpen)
                .accessibilityHidden(!model.isDrawerOpen)
                .accessibilityAction(.escape) { model.closeDrawer() }
        } else {
            content.accessibilityHidden(model.isDrawerOpen)
        }
    }
}

/// The drawer goes where the model puts it (the menu button, a place chosen, a sign-out) with the same settle as a finger let go.
private struct Follows: ViewModifier {
    let model: PhoneShellModel
    let motion: DrawerMotion
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .onAppear { motion.settle(open: model.isDrawerOpen, speed: 0, animated: false) }
            .onChange(of: model.isDrawerOpen) { _, open in
                if open != motion.isOpen { motion.settle(open: open, speed: 0, animated: !reduceMotion) }
            }
    }
}
