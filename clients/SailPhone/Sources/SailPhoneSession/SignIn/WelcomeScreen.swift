import SailAPI
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// The first run and every sign-out: one question at a time, as SailKit's ``Welcome`` asks it. Welcome asks for the server's address;
/// Enroll, where this device never signed in, for the ticket the admin gave; Welcome back offers the passkey. One field, one primary,
/// the wording the Mac says. A step under way holds the screen still: the primary says what is happening, the field stops taking
/// text, and what stands under the field has a place of its own, so nothing moves when words appear in it.
public struct WelcomeScreen: View {
    private let model: WelcomeModel
    private let version: String?
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @ScaledMetric(relativeTo: .body) private var line = 22.0

    public init(model: WelcomeModel, version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) {
        self.model = model
        self.version = version
    }

    private var welcome: Welcome { model.welcome }

    public var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: Look.Space.xxl)
                    header
                    Spacer(minLength: Look.Space.x3l)
                    form
                    Spacer(minLength: Look.Space.xxl)
                    Text(Welcome.version(version))
                        .sailMono(.eyebrow)
                        .foregroundStyle(Color(look.textTertiary))
                        .padding(.bottom, Look.Space.l)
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
        .onChange(of: model.claims) { focused = welcome.field != nil }
        .onChange(of: model.address) { model.addressEdited() }
        .accessibilityIdentifier("welcome")
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: Look.Space.l) {
            if welcome.showsMark { SailMark(side: 64) }
            Text(welcome.title)
                .sailTitle(.display)
                .foregroundStyle(Color(look.text))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(welcome.lede)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .id(welcome.screen)
        .transition(.opacity)
    }

    // MARK: Form

    private var form: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            if let banner = welcome.banner { Notice(words: banner, symbol: "info.circle") }
            if welcome.screen != .address, welcome.plane != nil { serverChip }
            if let field = welcome.field { fieldBlock(field) }
            primary
            if welcome.screen == .back { status.padding(.top, -Look.Space.xs) }
            if let other = welcome.other { otherLine(other) }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: welcome.screen)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: model.isBusy)
    }

    private var serverChip: some View {
        HStack(spacing: Look.Space.s) {
            Image(systemName: "globe")
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
            Text(welcome.host)
                .sailText(.label)
                .foregroundStyle(Color(look.text))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Look.Space.s)
            Button(Welcome.changeLink) { model.change() }
                .sailText(.label)
                .foregroundStyle(Color(look.textSecondary))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .disabled(model.isBusy)
                .accessibilityIdentifier("welcome-change")
        }
        .padding(.leading, Look.Space.m)
        .frame(minHeight: 44)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .accessibilityElement(children: .contain)
    }

    private func fieldBlock(_ field: Welcome.Field) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            Text(field.label)
                .sailText(.label)
                .foregroundStyle(Color(look.textSecondary))
            entry(field)
            status
        }
        .id(welcome.screen)
    }

    @ViewBuilder
    private func entry(_ field: Welcome.Field) -> some View {
        let box = RoundedRectangle(cornerRadius: Look.Corner.box)
        Group {
            if field.secure {
                SecureField(field.placeholder, text: Bindable(model).ticket)
                    .textContentType(.oneTimeCode)
                    .accessibilityIdentifier("welcome-ticket")
            } else {
                TextField(field.placeholder, text: Bindable(model).address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .accessibilityIdentifier("welcome-address")
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(.go)
        .onSubmit { model.primary() }
        .focused($focused)
        .sailText(.body)
        .foregroundStyle(Color(look.text))
        .padding(.horizontal, Look.Space.m)
        .frame(minHeight: Look.Size.bar + 8)
        .background(Color(look.field), in: box)
        .overlay(box.strokeBorder(Color(focused ? look.focus : look.separatorStrong), lineWidth: focused ? 2 : Look.hairline))
        .disabled(welcome.stage == .creating || welcome.stage == .signingIn)
    }

    /// What stands under the field, in a place of its own: why a step failed, what a cancelled sheet left, what the sheet up now asks,
    /// else the field's help. Two lines are kept for it, so words coming and going move nothing.
    private var status: some View {
        let said = welcome.said, field = welcome.field
        return VStack(alignment: .leading, spacing: 2) {
            if !said.isEmpty {
                ForEach(Array(said.enumerated()), id: \.offset) { place, words in
                    Text(words)
                        .sailText(.small)
                        .foregroundStyle((place == 0 ? Color(look.error) : Color(look.textSecondary)))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let cancelled = welcome.cancelled {
                Text(cancelled).sailText(.small).foregroundStyle(Color(look.textSecondary))
            } else if let note = welcome.note {
                Text(note.words).sailText(.small).foregroundStyle(Color(look.textSecondary))
            } else if let field, welcome.screen != .back {
                Text(field.help).sailText(.small).foregroundStyle(Color(look.textTertiary))
            }
        }
        .frame(maxWidth: .infinity, minHeight: line * 2, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("welcome-status")
    }

    private var primary: some View {
        Button { model.primary() } label: {
            HStack(spacing: Look.Space.s) {
                if model.isBusy { ProgressView().tint(Color(look.onAccent)) }
                Text(welcome.busyWord ?? welcome.primary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PrimaryButtonStyle(enabled: model.canContinue || model.isBusy))
        .allowsHitTesting(model.canContinue)
        .accessibilityIdentifier("welcome-primary")
        .accessibilityAddTraits(.isButton)
    }

    private func otherLine(_ other: Welcome.Other) -> some View {
        HStack(spacing: Look.Space.xs) {
            Text(other.before)
                .foregroundStyle(Color(look.textSecondary))
            Button(other.link) { model.other() }
                .foregroundStyle(Color(look.text))
                .underline(true, color: Color(look.separatorDashed))
                .disabled(model.isBusy)
                .accessibilityIdentifier("welcome-other")
            if let after = other.after { Text(after).foregroundStyle(Color(look.textSecondary)) }
        }
        .sailText(.label)
        .frame(maxWidth: .infinity, minHeight: 44)
        .multilineTextAlignment(.center)
    }
}

/// The one primary of a screen: the flare while it can be pressed, a well while it cannot or a step is under way.
private struct PrimaryButtonStyle: ButtonStyle {
    let enabled: Bool
    @Environment(\.look) private var look

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .sailText(.labelStrong)
            .foregroundStyle(enabled ? Color(look.onAccent) : Color(look.textTertiary))
            .frame(minHeight: Look.Size.bar + 8)
            .background(enabled ? Color(look.accent) : Color(look.fillWellStrong), in: RoundedRectangle(cornerRadius: Look.Corner.box))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
    }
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
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
    }
}
