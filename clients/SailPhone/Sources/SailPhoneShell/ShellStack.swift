import SailAPI
import SailTouchLook
import SwiftUI

/// A stack of pages over a root, its path the model's: a page is on screen because its destination is in the path, and Back, the edge
/// swipe and a page taking itself off all change that path and nothing else. Every page pushed hides the tab bar.
struct ShellStack<Screens: PhoneScreens, Root: View>: View {
    let model: PhoneShellModel
    let tab: PhoneTab
    let me: Me
    let screens: Screens
    let path: Binding<[PhoneDestination]>
    let title: String
    /// Whether the bar draws the title: a work page's does; a tab's root says its place by the tab and the menu, so its title is kept
    /// for VoiceOver and the Back button's menu only.
    let drawsTitle: Bool
    /// Brings the side column or drawer out, where it is not in sight: the bar's menu button.
    let menu: (@MainActor () -> Void)?
    @ViewBuilder let root: Root
    @Environment(\.look) private var look

    var body: some View {
        NavigationStack(path: path) {
            root
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(removing: drawsTitle ? nil : .title)
                .toolbar {
                    if drawsTitle { BarTitleItem(title) }
                    if let menu {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { menu() } label: {
                                LineIconView(icon: .menu, size: TouchIcon.barLine)
                            }
                            .tip("Open menu")
                            .accessibilityIdentifier("open-drawer")
                        }
                    }
                }
                // A tab's root: the tab bar stands at its foot, and a toast above it.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if menu != nil { Color.clear.frame(height: 0).toastFloor() }
                }
                .environment(\.rootHasMenu, menu != nil)
                .navigationDestination(for: PhoneDestination.self) { destination in
                    OnTop(model: model, destination: destination, tab: tab) { screens.screen(for: destination, me: me) }
                        .toolbar(.hidden, for: .tabBar)
                }
        }
        .background(Color(look.surface).ignoresSafeArea())
    }
}

/// A page of a path told whether it is the one on top: read in a view of its own, so the page redraws when the path or the tab changes.
private struct OnTop<Page: View>: View {
    let model: PhoneShellModel
    let destination: PhoneDestination
    let tab: PhoneTab
    @ViewBuilder let page: Page

    var body: some View {
        page.environment(\.threadIsOnTop, model.isOnTop(destination, in: tab))
    }
}
