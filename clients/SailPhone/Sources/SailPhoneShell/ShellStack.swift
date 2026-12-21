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
    let titleMode: NavigationBarItem.TitleDisplayMode
    /// Brings the side column or drawer out, where it is not in sight: the bar's menu button.
    let menu: (@MainActor () -> Void)?
    @ViewBuilder let root: Root
    @Environment(\.look) private var look

    var body: some View {
        NavigationStack(path: path) {
            root
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(titleMode)
                .toolbar {
                    if let menu {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { menu() } label: {
                                Image(systemName: "line.3.horizontal")
                            }
                            .tip("Open menu")
                            .accessibilityIdentifier("open-drawer")
                        }
                    }
                }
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
