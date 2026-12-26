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
    /// Why Sign in again was refused, said under the card; nothing while it was not asked or it worked.
    private(set) var signInAgainLines: [String] = []
    /// When the passkeys began to be read, for their skeleton's pulse.
    private(set) var passkeysAsked: Date?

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

    /// Reads the person's passkeys again; the last answer stays, dimmed, while a call fails. With no one to ask as, the read is answered
    /// at once: no passkeys where no one is signed in, the vault's words where it would not give the session up.
    func load() async {
        if passkeysAsked == nil { passkeysAsked = now() }
        let held: SailClient?
        do throws(AccountRefusal) {
            held = try app.flow.signedInClient()
        } catch {
            passkeys.failed(saying: error.lines(on: app.device))
            return
        }
        guard let client = held else {
            passkeys.take(.success([]), at: host)
            return
        }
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
        signInAgainLines = []
        app.flow.signInAgain { [weak self] refusal in self?.signInAgainLines = refusal.lines(on: self?.app.device ?? .mac) }
    }
}

/// Who is signed in, at which server and until when, and with which passkeys: pushed in Settings, or the sheet's first page, with its
/// close, where a place asks for Account itself. The person large at its head, so the bar names the page only to VoiceOver and Back's
/// menu; a card of their email, the server and the session's end (and Sign in again as it ends); the passkeys on a card of their own.
/// Sign out is Settings'.
struct AccountScreen: View {
    @State private var model: AccountScreenModel
    @Environment(\.look) private var look

    init(app: PhoneApp) {
        _model = State(initialValue: AccountScreenModel(app: app))
    }

    var body: some View {
        let _ = model.app.flowRevision
        ScrollView {
            VStack(spacing: 0) {
                person
                details.padding(.top, TouchCard.apart)
                TouchCardLines(model.planeLines + model.signInAgainLines)
                if !model.planeLines.isEmpty { tryAgain }
                TouchCardHead(AccountPage.passkeysHead)
                passkeys
            }
            .padding(.horizontal, TouchCard.side)
            .padding(.bottom, Look.Space.x3l)
            .frame(maxWidth: Look.readableWidth)
            .frame(maxWidth: .infinity)
            .easesSteps(on: model.planeLines + model.signInAgainLines)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(look.panel).ignoresSafeArea())
        .navigationTitle(UserMenuContent.Item.account.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 0, height: 0).accessibilityHidden(true) }
                .sharedBackgroundVisibility(.hidden)
        }
        .task { await model.load() }
        .refreshable {
            await model.tryAgain()
            await model.load()
        }
        .accessibilityIdentifier("account")
    }

    // MARK: The person

    private var person: some View {
        VStack(spacing: 0) {
            PersonAvatar(name: model.content.name, side: TouchIcon.heroAvatar)
                .padding(.bottom, Look.Space.m)
            Text(model.content.name)
                .sailText(.panelTitle)
                .foregroundStyle(Color(look.text))
                .multilineTextAlignment(.center)
            if !model.subtitle.isEmpty {
                Text(model.subtitle)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .multilineTextAlignment(.center)
                    .padding(.top, TouchCard.between)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Look.Space.s)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Email, server, the session

    private var details: some View {
        TouchCardGroup {
            if let email = model.email {
                TouchCardRow(AccountWords.email, value: email, cut: .middle) { TouchCardGlyph(.mail) }
                    .accessibilityElement(children: .combine)
            }
            TouchCardRow(AccountPage.controlPlane, value: model.host, cut: .middle) { TouchCardGlyph(.server) }
                .accessibilityElement(children: .combine)
            if let ending = model.ending {
                TouchCardRow(ending.said, tone: ending.soon ? .destructive : .plain) { TouchCardGlyph(.clock) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(ending.said)
                    .accessibilityValue(ending.until ?? "")
            }
            if model.offersSignInAgain { signInAgain }
        }
    }

    /// Sign in again, busy in place while under way at full strength, its words saying the work; the flow starts nothing more until
    /// it ends.
    private var signInAgain: some View {
        let busy = model.isActing
        return Button { model.signInAgain() } label: {
            TouchCardRow(busy ? AccountWords.signingIn : AccountWords.signInAgain) {
                if busy { ProgressView().controlSize(.small) } else { TouchCardGlyph(.key) }
            }
            .animation(.linear(duration: Look.Timing.fade), value: busy)
        }
        .buttonStyle(TouchCardPress())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(busy ? AccountWords.signingIn : AccountWords.signInAgain)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("account-sign-in-again")
    }

    /// Try again, under the server's refusal: busy in place while the check is under way.
    private var tryAgain: some View {
        Button { Task { await model.tryAgain() } } label: {
            BusyLabel(AccountWords.tryAgain, busy: model.trying, saying: AccountPage.trying)
                .sailText(.label)
                .foregroundStyle(Color(look.text))
                .tint(Color(look.text))
                .padding(.horizontal, TouchCard.lead)
                .frame(minHeight: Look.Size.bar)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.trying)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("account-try-again")
    }

    // MARK: Passkeys

    @ViewBuilder private var passkeys: some View {
        let answered = model.passkeys
        if answered.waiting {
            TouchCardGroup {
                ForEach(0 ..< AccountWords.skeletonRows, id: \.self) { index in
                    TouchCardRowSkeleton(index: index, since: model.passkeysAsked)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AccountWords.readingPasskeys)
        } else {
            VStack(spacing: 0) {
                if !model.passkeyRows.isEmpty || answered.failure == nil {
                    TouchCardGroup {
                        ForEach(model.passkeyRows, id: \.id) { row in
                            TouchCardRow(row.label, detail: row.added, value: row.trailing) { TouchCardGlyph(.key) }
                                .accessibilityElement(children: .combine)
                        }
                        if model.passkeyRows.isEmpty { TouchCardRow(AccountWords.noPasskeys, tone: .quiet) { TouchCardGlyph(.key) } }
                    }
                    .opacity(answered.dimmed ? Look.dim : 1)
                }
                TouchCardLines(answered.failure ?? [])
            }
        }
    }
}

/// What the Account page says that the kit's words do not.
enum AccountWords {
    static let email = "Email", signInAgain = "Sign in again", signingIn = "Signing in", tryAgain = "Try again"
    static let noPasskeys = "No passkeys", readingPasskeys = "Reading your passkeys"
    /// How many rows stand for the passkeys while they are read: most people hold one on each of two devices.
    static let skeletonRows = 2
}
