import SailAPI
import SailTouchLook
import SwiftUI

/// A compact width: the page fills the screen and the side column is a drawer laid over it from the leading edge, with the page dimmed
/// and shut to touch beneath. A swipe from the leading edge draws it out, following the finger; a swipe back, a tap on the dim page
/// or choosing a place puts it away. Reduce Motion makes it appear without sliding.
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
                DetailHost(model: model, me: me, screens: screens, menu: { model.openDrawer() })
                    .disabled(model.isDrawerOpen)
                    .accessibilityHidden(model.isDrawerOpen)
                if !model.isDrawerOpen {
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
                SideColumn(model: model, me: me) { screens.channels(model: model, me: me) }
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
