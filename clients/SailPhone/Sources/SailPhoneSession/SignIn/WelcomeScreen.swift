import SailAPI
import SailDesign
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// The first run and every sign-out: one question at a time, as SailKit's ``Welcome`` asks it, in the iPhone's own short words
/// (``WelcomeWords``). Welcome asks for the server's address; Enroll, where this device never signed in, for the ticket the admin
/// gave; Welcome back offers the passkey. Every screen is one column: Sail's mark, the title, at most one sentence, the server (with
/// Change) or the field, the ink primary and one quiet line, a little above the middle; the version at the foot. A step under way
/// holds the screen still: the primary says what is happening and the field stops taking text. Too tall for the screen (the largest
/// text, the keyboard up), the column scrolls.
public struct WelcomeScreen: View {
    private let model: WelcomeModel
    private let version: String?
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var selection: TextSelection?

    public init(model: WelcomeModel, version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) {
        self.model = model
        self.version = version
    }

    private var welcome: Welcome { model.welcome }

    public var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: Look.Space.x3l)
                    column.padding(.bottom, WelcomeMeasure.lift)
                    Spacer(minLength: Look.Space.x3l)
                    Text(Welcome.version(version))
                        .sailText(.small)
                        .foregroundStyle(Color(look.textTertiary))
                        .padding(.bottom, Look.Space.s)
                }
                .padding(.horizontal, Look.Space.xxl)
                .frame(maxWidth: Look.readableWidth)
                .frame(maxWidth: .infinity)
                .frame(minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color(look.surface).ignoresSafeArea())
        .onChange(of: model.claims) { claimKeys() }
        .onChange(of: model.address) { model.addressEdited() }
        .onChange(of: focused) { selectDefault() }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: welcome)
        .accessibilityIdentifier("welcome")
    }

    // MARK: The column

    private var column: some View {
        VStack(spacing: 0) {
            SailMark(side: BrandGlyph.side)
                .padding(.bottom, Look.Space.l)
            Text(welcome.title)
                .sailTitle(.display)
                .foregroundStyle(Color(look.text))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let lede = model.holdsPasskey ? WelcomeWords.alreadyHeld(on: welcome.device) : WelcomeWords.lede(welcome.screen) {
                Text(lede)
                    .sailText(.body)
                    .foregroundStyle(Color(look.textSecondary))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Look.Space.s)
            }
            if showsServer { serverLine }
            controls.padding(.top, showsServer ? Look.Space.s : Look.Space.xxl)
        }
    }

    /// The server is said once, under the title, wherever it is known and not being typed.
    private var showsServer: Bool {
        welcome.screen != .address && welcome.plane != nil
    }

    private var controls: some View {
        VStack(spacing: 0) {
            if let banner = welcome.banner {
                Notice(words: banner, symbol: "info.circle").padding(.bottom, Look.Space.m)
            }
            if welcome.screen != .back, welcome.field != nil, !model.holdsPasskey {
                entry
                status(alignment: .leading)
            }
            primary.padding(.top, Look.Space.m)
            if welcome.screen == .back { status(alignment: .center) }
            if !model.holdsPasskey, let other = WelcomeWords.other(welcome.screen, on: welcome.device) {
                otherLine(other).padding(.top, Look.Space.xs)
            }
        }
    }

    // MARK: Parts

    /// The server, said once, as a line of fact: the globe, the host as typed (never a scheme), and Change, a link with a 44 pt
    /// target of its own. On one line where the host fits whole, else the host wrapped and Change under it: never cut short.
    private var serverLine: some View {
        let host = HStack(alignment: .firstTextBaseline, spacing: Look.Space.xs) {
            Image(systemName: "globe")
                .sailText(.small)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
            Text(welcome.host)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .multilineTextAlignment(.center)
                .accessibilityLabel("Server \(welcome.host)")
        }
        let change = link(Welcome.changeLink) { model.change() }
            .accessibilityLabel("Change server")
            .accessibilityIdentifier("welcome-change")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Look.Space.xs) {
                host.fixedSize()
                change
            }
            VStack(spacing: 0) {
                host.fixedSize(horizontal: false, vertical: true)
                change
            }
        }
        .frame(maxWidth: .infinity, minHeight: WelcomeMeasure.target)
        .accessibilityElement(children: .contain)
    }

    private var entry: some View {
        let box = RoundedRectangle(cornerRadius: WelcomeMeasure.corner)
        let ticket = welcome.screen == .ticket, label = (welcome.field ?? Welcome.addressField).label
        return Group {
            if ticket {
                SecureField(WelcomeWords.placeholder(.ticket), text: Bindable(model).ticket)
                    .textContentType(.oneTimeCode)
                    .accessibilityIdentifier("welcome-ticket")
            } else {
                TextField(WelcomeWords.placeholder(.address), text: Bindable(model).address, selection: $selection)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .accessibilityIdentifier("welcome-address")
            }
        }
        .accessibilityLabel(label)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(.go)
        .onSubmit { model.primary() }
        .focused($focused)
        .sailText(.body)
        .foregroundStyle(Color(look.text))
        .padding(.horizontal, Look.Space.m)
        .frame(minHeight: WelcomeMeasure.height)
        .background(Color(look.field), in: box)
        .overlay(box.strokeBorder(Color(focused ? look.focus : look.separatorStrong), lineWidth: focused ? 2 : Look.hairline))
        .disabled(welcome.stage == .creating || welcome.stage == .signingIn)
        .id(welcome.screen)
    }

    /// What a step left, under the field (on Welcome back, under the primary): why it failed and what to do, in the server's words;
    /// what a cancelled sheet left; or why the sheet up now is up. Nothing at rest.
    @ViewBuilder
    private func status(alignment: HorizontalAlignment) -> some View {
        let said = welcome.said
        let quiet = WelcomeWords.cancelled(welcome) ?? WelcomeWords.note(welcome.stage, on: welcome.device)
        if !said.isEmpty || quiet != nil {
            VStack(alignment: alignment, spacing: 2) {
                if said.isEmpty, let quiet {
                    Text(quiet).foregroundStyle(Color(look.textSecondary))
                } else {
                    ForEach(Array(said.enumerated()), id: \.offset) { place, words in
                        Text(words).foregroundStyle(place == 0 ? Color(look.error) : Color(look.textSecondary))
                    }
                }
            }
            .sailText(.small)
            .multilineTextAlignment(alignment == .center ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .top))
            .padding(.top, Look.Space.s)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("welcome-status")
        }
    }

    /// The one primary, the phone's ink primary across the width (as the guided sign-in's): dimmed while its field is empty, its
    /// spinner and "-ing" word while a step is under way.
    private var primary: some View {
        Button { model.primary() } label: {
            HStack(spacing: Look.Space.s) {
                if model.isBusy { ProgressView().controlSize(.small).tint(Color(look.onInverse)) }
                Text(welcome.busyWord ?? (model.holdsPasskey ? WelcomeWords.signIn : WelcomeWords.primary(welcome.screen))).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(kind: .inkPrimary, look: look))
        .disabled(!model.canContinue && !model.isBusy)
        .allowsHitTesting(model.canContinue)
        .accessibilityIdentifier("welcome-primary")
    }

    /// The quiet line: a question and its link, on one line where it fits, else the link under it.
    private func otherLine(_ other: (before: String, link: String)) -> some View {
        let question = Text(other.before).sailText(.body).foregroundStyle(Color(look.textSecondary))
        let answer = link(other.link) { model.other() }.accessibilityIdentifier("welcome-other")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                question
                answer
            }
            VStack(spacing: 0) {
                question.multilineTextAlignment(.center)
                answer
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// A link as the design draws one: ink words on a `line-3` underline, with a 44 pt target round them. Still while a step is
    /// under way.
    private func link(_ words: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(words)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .underline(true, color: Color(look.separatorDashed))
                .padding(.horizontal, Look.Space.xs)
                .frame(minWidth: WelcomeMeasure.target, minHeight: WelcomeMeasure.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(model.isBusy)
    }

    /// The field shown takes the keys: at once, and again once it is drawn, since a claim that comes with a new screen comes before
    /// that screen's field exists.
    private func claimKeys() {
        let wanted = welcome.field != nil
        focused = wanted
        DispatchQueue.main.async { focused = wanted }
    }

    /// Sail's own address, put in the field on a first run, is selected whole as the field takes the keys: a self-hoster types
    /// theirs over it in one go.
    private func selectDefault() {
        guard focused, welcome.screen == .address, model.address == Account.defaultServer else { return }
        let address = model.address
        selection = TextSelection(range: address.startIndex ..< address.endIndex)
    }
}

/// The welcome's measures, from the design's tokens: the field and the primary one height and one corner (the card button's), the
/// least target of a link, and how far over the middle the column stands.
enum WelcomeMeasure {
    static let height = Look.Size.bar, corner = Look.Corner.box, target = Look.Size.bar
    /// The column is centred over this much more room under it than over it, so it stands a little above the middle.
    static let lift = 4 * Look.Space.x3l
}

/// A line of words in a well, with a symbol: the welcome's banner.
struct Notice: View {
    let words: String
    let symbol: String
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
            Image(systemName: symbol).foregroundStyle(Color(look.textSecondary)).accessibilityHidden(true)
            Text(words).sailText(.small).foregroundStyle(Color(look.text)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Look.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: WelcomeMeasure.corner))
    }
}
