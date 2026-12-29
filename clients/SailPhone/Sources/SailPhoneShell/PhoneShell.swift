import SailAPI
import SailTouchLook
import SwiftUI

/// The app's root: signed out, the screens' sign-in; signed in, the tabs in a compact width and the side column beside its work in a
/// regular one (an iPad, a folded-open phone). Settings and a new thread are sheets over either. The sign-in and the shell fade into
/// one another (DESIGN-SYSTEM.md section 3.7, launch): neither cuts.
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
        TouchBar.dress()
    }

    public var body: some View {
        ZStack {
            if let me = model.me {
                Group {
                    if sizeClass == .compact {
                        CompactShell(model: model, me: me, screens: screens)
                    } else {
                        RegularShell(model: model, me: me, screens: screens)
                    }
                }
                .arrives()
            } else {
                screens.signIn(model: model).arrives()
            }
        }
        .fades(on: model.me != nil)
        .environment(\.phoneShell, model)
        .toastStage(model.toasts)
        .sheet(item: Binding(get: { model.presented }, set: { if $0 == nil { model.dismissPresented() } })) { destination in
            if let me = model.me { Presented(model: model, me: me, screens: screens, destination: destination).environment(\.toasts, model.toasts) }
        }
        .sailLook()
    }
}

/// Settings presented over the app, on its first page or on Account, which a place may ask for itself: in a bar of its own, with the
/// one button that puts it away on whichever page is the sheet's first. Each page names itself in the bar.
private struct Presented<Screens: PhoneScreens>: View {
    let model: PhoneShellModel
    let me: Me
    let screens: Screens
    let destination: PhoneDestination

    var body: some View {
        NavigationStack {
            screens.screen(for: destination, me: me)
                .toolbar { SheetClose("Close", id: "presented-dismiss") { model.dismissPresented() } }
        }
        .environment(\.phoneShell, model)
        .sailLook()
    }
}
