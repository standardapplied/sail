import Observation
import SailAPI
import SailDesign
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// The Account page's state on the phone, thin on purpose: who is signed in as ``AccountFlow`` says it (the same words the Mac's
/// user menu and Account page use, from SailKit's ``UserMenuContent`` and ``AccountPage``), and the person's passkeys read when the
/// screen shows. The shared model the Mac's `AccountModel` is becoming replaces this when it lands in SailKit.
@MainActor @Observable
final class AccountScreenModel {
    private(set) var passkeys = AccountPage.Answered<[OwnPasskey]>()
    /// Why Sign out was refused, said under the button; nothing while it was not asked or it worked.
    private(set) var signOutLines: [String] = []
    var confirmingSignOut = false

    @ObservationIgnored let app: PhoneApp
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }
    @ObservationIgnored var clock = AccountPage.Clock()
    @ObservationIgnored private var loads = 0

    init(app: PhoneApp) {
        self.app = app
    }

    var standing: SignedIn? { app.flow.standing }
    var content: UserMenuContent { app.flow.menuContent }
    var host: String { standing?.controlPlane.named ?? "" }
    var whoami: Whoami? { standing.flatMap { try? $0.whoami.get() } }
    var handle: String { whoami?.fde ?? standing?.fde ?? "" }
    var email: String? { whoami?.email.flatMap { $0.isEmpty ? nil : $0 } }

    /// "@handle · Role", the line under the name.
    var subtitle: String {
        ["@" + handle, content.role].compactMap { $0 }.filter { $0 != "@" }.joined(separator: " · ")
    }

    var ending: AccountPage.Ending? {
        standing.map { AccountPage.ending($0.until, now: now(), clock: clock) }
    }

    /// Why the server does not answer, said as its refusal says it, else why Sign in again was refused.
    var planeLines: [String] {
        guard case let .failure(refusal)? = standing?.whoami else { return [] }
        return refusal.lines(on: app.device)
    }

    var offersSignInAgain: Bool { ending?.soon == true }
    var trying: Bool { app.flow.checks > 0 }
    var isActing: Bool { app.flow.isActing }

    var passkeyRows: [AccountPage.PasskeyRow] {
        passkeys.value.map { AccountPage.passkeyRows($0, now: now(), clock: clock, on: app.device) } ?? []
    }

    /// Reads the person's passkeys again; the last answer stays, dimmed, while a call fails.
    func load() async {
        guard let client = app.flow.client() else { return }
        loads += 1
        let load = loads
        let answer: Result<[OwnPasskey], SailError>
        do throws(SailError) {
            answer = .success(try await client.send(.passkeys).passkeys)
        } catch {
            answer = .failure(error)
        }
        guard load == loads else { return }
        passkeys.take(answer, at: host)
    }

    func tryAgain() async {
        await app.flow.refresh()
    }

    func signInAgain() {
        app.flow.signInAgain { [weak self] refusal in self?.signOutLines = refusal.lines(on: self?.app.device ?? .mac) }
    }

    func signOut() {
        signOutLines = app.signOut()
    }
}

/// Who is signed in, at which server, with which passkeys, and the way out. Sign out asks first.
struct AccountScreen: View {
    @State private var model: AccountScreenModel
    @Environment(\.look) private var look

    init(app: PhoneApp) {
        _model = State(initialValue: AccountScreenModel(app: app))
    }

    var body: some View {
        let _ = model.app.flowRevision
        ScrollView {
            VStack(alignment: .leading, spacing: Look.Space.xxl) {
                person
                serverGroup
                passkeysGroup
                signOut
            }
            .padding(.horizontal, Look.Space.l)
            .padding(.top, Look.Space.l)
            .padding(.bottom, Look.Space.x3l)
            .frame(maxWidth: Look.readableWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(look.surface).ignoresSafeArea())
        .task { await model.load() }
        .refreshable {
            await model.tryAgain()
            await model.load()
        }
        .accessibilityIdentifier("account")
    }

    // MARK: Person

    private var person: some View {
        HStack(spacing: Look.Space.l) {
            PersonAvatar(name: model.content.name, side: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.content.name)
                    .sailTitle(.title)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(2)
                Text(model.subtitle)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                if let email = model.email {
                    Text(email)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textTertiary))
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Server

    private var serverGroup: some View {
        AccountGroup(AccountPage.controlPlane) {
            VStack(spacing: 0) {
                DetailRow(title: "Address", detail: model.host)
                if let ending = model.ending {
                    Rule()
                    DetailRow(title: ending.said, detail: nil, emphasised: ending.soon)
                }
                if !model.planeLines.isEmpty {
                    Rule()
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.planeLines.enumerated()), id: \.offset) { place, words in
                            Text(words).sailText(.small).foregroundStyle((place == 0 ? Color(look.error) : Color(look.textSecondary)))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Look.Space.m)
                    Rule()
                    HStack(spacing: Look.Space.l) {
                        LinkButton(model.trying ? AccountPage.trying : "Try again", id: "account-try-again") { Task { await model.tryAgain() } }
                            .disabled(model.trying)
                    }
                    .padding(.horizontal, Look.Space.m)
                }
                if model.offersSignInAgain {
                    Rule()
                    HStack {
                        LinkButton("Sign in again", id: "account-sign-in-again") { model.signInAgain() }.disabled(model.isActing)
                    }
                    .padding(.horizontal, Look.Space.m)
                }
            }
        }
    }

    // MARK: Passkeys

    private var passkeysGroup: some View {
        AccountGroup(AccountPage.passkeysHead) {
            VStack(spacing: 0) {
                if model.passkeys.waiting {
                    DetailRow(title: "Loading", detail: nil, quiet: true)
                } else {
                    ForEach(Array(model.passkeyRows.enumerated()), id: \.element.id) { place, row in
                        if place > 0 { Rule() }
                        DetailRow(title: row.label, detail: row.said)
                    }
                    if model.passkeyRows.isEmpty, model.passkeys.failure == nil { DetailRow(title: "No passkeys", detail: nil, quiet: true) }
                    if let failure = model.passkeys.failure {
                        if !model.passkeyRows.isEmpty { Rule() }
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(failure.enumerated()), id: \.offset) { place, words in
                                Text(words).sailText(.small).foregroundStyle((place == 0 ? Color(look.error) : Color(look.textSecondary)))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Look.Space.m)
                    }
                }
            }
            .opacity(model.passkeys.dimmed ? Look.dim : 1)
        }
    }

    // MARK: Sign out

    private var signOut: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            Button { model.confirmingSignOut = true } label: {
                Text(UserMenuContent.Item.signOut.rawValue)
                    .sailText(.labelStrong)
                    .foregroundStyle(Color(look.error))
                    .frame(maxWidth: .infinity, minHeight: Look.Size.bar + 8)
                    .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline))
                    .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
            }
            .buttonStyle(.plain)
            .disabled(model.isActing)
            .accessibilityIdentifier("account-sign-out")
            ForEach(Array(model.signOutLines.enumerated()), id: \.offset) { place, words in
                Text(words).sailText(.small).foregroundStyle((place == 0 ? Color(look.error) : Color(look.textSecondary)))
            }
        }
        .confirmationDialog("Sign out of \(model.host)?", isPresented: $model.confirmingSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { model.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("What you started on the server keeps running. Sign in again with a passkey.")
        }
    }
}

/// A group of the page: a small head over a well of rows.
private struct AccountGroup<Content: View>: View {
    let title: String
    let content: Content
    @Environment(\.look) private var look

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            Text(title.uppercased())
                .sailMono(.eyebrow)
                .foregroundStyle(Color(look.textTertiary))
                .padding(.horizontal, Look.Space.xs)
                .accessibilityAddTraits(.isHeader)
            content
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
                .clipShape(RoundedRectangle(cornerRadius: Look.Corner.box))
        }
    }
}

/// A row of a group: a title, and what it says beside or under it.
private struct DetailRow: View {
    let title: String
    let detail: String?
    var emphasised = false
    var quiet = false
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .sailText(.label)
                .foregroundStyle((quiet ? Color(look.textTertiary) : emphasised ? Color(look.error) : Color(look.text)))
            if let detail {
                Text(detail)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .padding(.horizontal, Look.Space.m)
        .padding(.vertical, Look.Space.s)
        .accessibilityElement(children: .combine)
    }
}

private struct Rule: View {
    @Environment(\.look) private var look

    var body: some View {
        Rectangle().fill(Color(look.separator)).frame(height: Look.hairline)
    }
}

private struct LinkButton: View {
    let title: String
    let id: String
    let action: () -> Void
    @Environment(\.look) private var look

    init(_ title: String, id: String, action: @escaping () -> Void) {
        self.title = title
        self.id = id
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .sailText(.label)
            .foregroundStyle(Color(look.text))
            .frame(minHeight: 44)
            .accessibilityIdentifier(id)
    }
}
