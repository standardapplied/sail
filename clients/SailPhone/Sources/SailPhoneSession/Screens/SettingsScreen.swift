import SailAPI
import SailDesign
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// Settings, a sheet over the app, its bar the sheet's (Settings, the close at its leading end): cards of rows, top to bottom the
/// person's Account (pushed in the sheet), Notifications and the server, the app's version, and Sign out on a card of its own.
/// Change server and Sign out each ask first and leave the server; busy in place while under way, a refusal said under the card.
struct SettingsScreen: View {
    @State private var model: SettingsModel
    @Environment(\.look) private var look
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    /// Settings, on Account where `opensAccount`.
    init(app: PhoneApp, opensAccount: Bool = false) {
        let model = SettingsModel(app: app)
        model.showsAccount = opensAccount
        _model = State(initialValue: model)
    }

    var body: some View {
        let _ = model.app.flowRevision
        ScrollView {
            VStack(spacing: TouchCard.apart) {
                TouchCardGroup { account }
                TouchCardGroup {
                    notifications
                    server
                }
                TouchCardGroup { about }
                VStack(spacing: 0) {
                    TouchCardGroup { signOut }
                    TouchCardLines(model.refusal)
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
        .buttonStyle(TouchCardPress())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(UserMenuContent.Item.account.rawValue)
        .accessibilityValue(model.name)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings-account")
    }

    private var notifications: some View {
        Button {
            if let url = SettingsModel.noticeSettings { openURL(url) }
        } label: {
            TouchCardRow(SettingsWords.notifications, value: model.notices, opens: true) { TouchCardGlyph(.bell) }
        }
        .buttonStyle(TouchCardPress())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SettingsWords.notifications)
        .accessibilityValue(model.notices ?? "")
        .accessibilityHint(SettingsWords.notificationsHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings-notifications")
    }

    private var server: some View {
        Button { model.ask(.changeServer) } label: {
            TouchCardRow(AccountPage.controlPlane, value: model.host, opens: true) { TouchCardGlyph(.server) }
        }
        .buttonStyle(TouchCardPress())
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

    private var signOut: some View {
        // Busy in place: the spinner stands in the glyph's box and the words say the work; the row keeps its height and width.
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
        .buttonStyle(TouchCardPress())
        // Under way it stands at full strength, its words saying the work; a tap then asks nothing (``SettingsModel/ask(_:)``).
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
