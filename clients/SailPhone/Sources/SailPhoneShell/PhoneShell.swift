import SailAPI
import SailTouchLook
import SwiftUI

/// The app's root: signed out, the screens' sign-in; signed in, the tabs in a compact width and the side column beside its work in a
/// regular one (an iPad, a folded-open phone). Settings and a new thread are sheets over either.
///
/// The tab bar shows where the person browses and hides where they work: the three tabs' roots (Home, Inbox, Terminals) show it, and a
/// thread, a sub-thread or a terminal, pushed over one, is full screen with the system's Back.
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
        .environment(\.phoneShell, model)
        .sheet(item: Binding(get: { model.presented }, set: { if $0 == nil { model.dismissPresented() } })) { destination in
            if let me = model.me { Presented(model: model, me: me, screens: screens, destination: destination) }
        }
        .sailLook()
    }
}

/// A page presented over the app: in a bar of its own, with the one button that puts it away.
private struct Presented<Screens: PhoneScreens>: View {
    let model: PhoneShellModel
    let me: Me
    let screens: Screens
    let destination: PhoneDestination

    var body: some View {
        NavigationStack {
            screens.screen(for: destination, me: me)
                .navigationTitle(destination.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: destination == .account ? .confirmationAction : .cancellationAction) {
                        Button(destination == .account ? "Done" : "Cancel") { model.dismissPresented() }
                            .accessibilityIdentifier("presented-dismiss")
                    }
                }
        }
        .environment(\.phoneShell, model)
        .sailLook()
    }
}
