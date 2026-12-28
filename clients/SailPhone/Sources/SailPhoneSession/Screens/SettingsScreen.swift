import SailAPI
import SailDesign
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// Settings, a sheet over the app, its bar the sheet's (Settings, the close at its leading end): cards of rows, top to bottom the
/// person's Account (pushed in the sheet), Notifications and the server, the app's version, and Sign out on a card of its own.
/// Change server and Sign out each ask first and leave the server; busy in place while under way, a refusal said under that way's
/// own card. Its model is made once for the sheet, however often the shell makes this view again.
struct SettingsScreen: View {
    let app: PhoneApp
    @State private var held = HeldModel()

    var body: some View {
        SettingsPage(model: held.model(of: app))
    }
}

/// Settings' model, made the first time it is asked for and kept: the view that holds it in its state is made again with each redraw
/// of the sheet, and its model is not.
@MainActor
private final class HeldModel {
    private var made: SettingsModel?

    func model(of app: PhoneApp) -> SettingsModel {
        if let made { return made }
        let model = SettingsModel(app: app)
        made = model
        return model
    }
}

private struct SettingsPage: View {
    @Bindable var model: SettingsModel
    @Environment(\.look) private var look
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = model.app.flowRevision
        ScrollView {
            VStack(spacing: TouchCard.apart) {
                TouchCardGroup { account }
                VStack(spacing: 0) {
                    TouchCardGroup {
                        notifications
                        server
                    }
                    TouchCardLines(model.refused == .changeServer ? model.refusal : [])
                }
                TouchCardGroup { about }
                VStack(spacing: 0) {
                    TouchCardGroup { signOut }
                    TouchCardLines(model.refused == .signOut ? model.refusal : [])
                }
            }
            .padding(.horizontal, TouchCard.side)
            .padding(.top, Look.Space.s)
            .padding(.bottom, Look.Space.x3l)
            .frame(maxWidth: Look.readableWidth)
            .frame(maxWidth: .infinity)
            .easesSteps(on: model.refusal)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(look.panel).ignoresSafeArea())
        .barTitle(PhoneDestination.settings.title)
        .navigationDestination(isPresented: $model.showsAccount) { AccountScreen(app: model.app) }
        .task {
            model.show(model.app.takeSettingsLaunch())
            await model.readPermission()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.readPermission() } }
        }
        .accessibilityIdentifier("settings")
    }

    // MARK: Rows

    private var account: some View {
        Button { model.showsAccount = true } label: {
            TouchCardRow(UserMenuContent.Item.account.rawValue, value: model.name, opens: true) {
                PersonAvatar(name: model.name, side: TouchCard.avatar)
            }
        }
        .buttonStyle(.row(.card, id: "settings-account"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(UserMenuContent.Item.account.rawValue)
        .accessibilityValue(model.name)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings-account")
    }

    /// Notifications: On or Off, which open the system's settings of Sail's; Off where the system has not asked yet, which asks in
    /// place, busy while it asks; Unavailable, no button, where the build takes no pushes.
    @ViewBuilder private var notifications: some View {
        let tap = model.noticeTap, asking = model.askingSystem
        let row = TouchCardRow(
            SettingsWords.notifications, value: asking ? SettingsWords.asking : model.noticesSaid, opens: tap != .nothing
        ) {
            if asking { ProgressView().controlSize(.small) } else { TouchCardGlyph(.bell) }
        }
        if model.notices == .unavailable {
            row
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(SettingsWords.notifications)
                .accessibilityValue(model.noticesSaid ?? "")
                .accessibilityIdentifier("settings-notifications")
        } else {
            Button { pressNotifications(tap) } label: { row.animation(.linear(duration: Look.Timing.fade), value: asking) }
                .buttonStyle(.row(.card))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(SettingsWords.notifications)
                .accessibilityValue(asking ? SettingsWords.asking : model.noticesSaid ?? "")
                .accessibilityHint(tap == .ask ? SettingsWords.notificationsAskHint : SettingsWords.notificationsHint)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("settings-notifications")
        }
    }

    private func pressNotifications(_ tap: SettingsModel.NoticeTap) {
        switch tap {
        case .ask: Task { await model.askToNotify() }
        case .openSettings: if let url = SettingsModel.noticeSettings { openURL(url) }
        case .nothing: break
        }
    }

    private var server: some View {
        Button { model.ask(.changeServer) } label: {
            TouchCardRow(AccountPage.controlPlane, value: model.host, cut: .middle, opens: true) { TouchCardGlyph(.server) }
        }
        .buttonStyle(.row(.card))
        .disabled(!model.canLeave)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccountPage.controlPlane)
        .accessibilityValue(model.host)
        .accessibilityHint(UserMenuContent.Item.changeServer.rawValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings-server")
        .confirmationDialog(SettingsWords.changeServerTitle, isPresented: asking(.changeServer), titleVisibility: .visible) {
            Button(UserMenuContent.Item.changeServer.rawValue, role: .destructive) { Task { await model.confirm(.changeServer) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(SettingsWords.changeServerBody(model.host))
        }
    }

    private var about: some View {
        TouchCardRow(SettingsWords.about, value: model.version) { TouchCardGlyph(.info) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SettingsWords.about)
            .accessibilityValue(model.version.map { SettingsWords.version($0) } ?? "")
            .accessibilityIdentifier("settings-about")
    }

    /// Sign out, busy in place while under way: the spinner stands in the glyph's box and the words say the work, the row keeps its
    /// height and width and stands at full strength; a tap then asks nothing (``SettingsModel/ask(_:)``).
    private var signOut: some View {
        let busy = model.leaving == .signOut
        return Button { model.ask(.signOut) } label: {
            TouchCardRow(busy ? SettingsWords.signingOut : UserMenuContent.Item.signOut.rawValue, tone: .destructive) {
                if busy {
                    ProgressView().controlSize(.small).tint(Color(look.error))
                } else {
                    TouchCardGlyph(.leave)
                }
            }
            .animation(.linear(duration: Look.Timing.fade), value: busy)
        }
        .buttonStyle(.row(.card))
        .disabled(!model.canLeave && !busy)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(busy ? SettingsWords.signingOut : UserMenuContent.Item.signOut.rawValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings-sign-out")
        .confirmationDialog(SettingsWords.signOutTitle(model.host), isPresented: asking(.signOut), titleVisibility: .visible) {
            Button(UserMenuContent.Item.signOut.rawValue, role: .destructive) { Task { await model.confirm(.signOut) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(SettingsWords.signOutBody)
        }
    }

    /// Whether `way`'s question is up, as a dialog takes it.
    private func asking(_ way: SettingsModel.Leaving) -> Binding<Bool> {
        Binding(get: { model.asking == way }, set: { if !$0, model.asking == way { model.asking = nil } })
    }
}

/// What Settings says that the kit's words do not.
enum SettingsWords {
    static let notifications = "Notifications", about = "About", signingOut = "Signing out"
    static let notificationsHint = "Opens Sail's notifications in the iPhone's settings"
    static let notificationsAskHint = "Asks to let Sail notify you", asking = "Asking"
    static let changeServerTitle = "Change server?"
    static let signOutBody = "What you started on the server keeps running. Sign in again with a passkey."

    static func changeServerBody(_ host: String) -> String {
        "You sign out of \(host). What you started there keeps running."
    }

    static func signOutTitle(_ host: String) -> String {
        "Sign out of \(host)?"
    }

    static func version(_ version: String) -> String {
        "Version \(version)"
    }
}
