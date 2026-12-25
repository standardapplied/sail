import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI
import UIKit

public extension View {
    /// Shows over this view the sign-in sheets asked from `host` (``AgentSignIns/guided``): the app's root hosts those asked from
    /// the app, a sheet that offers Sign in its own.
    func guidedSignIns(_ host: SignInHost) -> some View {
        modifier(GuidedSignInHosting(host: host))
    }
}

/// A host of sign-in sheets: the one asked from it shows while the model says so; put away by a swipe, it is left (``GuidedSignIns/leave(_:)``).
private struct GuidedSignInHosting: ViewModifier {
    let host: SignInHost
    @Environment(\.agentSignIns) private var signIns

    func body(content: Content) -> some View {
        let guided = signIns?.guided
        let shown = guided?.shown.flatMap { $0.host == host ? $0 : nil }
        content.sheet(item: Binding(get: { shown }, set: { put in if put == nil, let shown { guided?.leave(shown.harness) } })) { shown in
            if let guided { GuidedSignInSheet(model: guided, harness: shown.harness, host: host) }
        }
    }
}

/// The sizes of a sign-in's sheet: its sides and its room under the grabber as People and agents and the rename have them; its parts a
/// cluster's gap apart; the code's field and its box a finger's height, their words a control's padding in from the edge.
enum GuidedSignInMeasure {
    static let side = Look.Space.xl
    static let underGrabber = Look.Space.l
    static let gap = Look.Space.m
    static let buttonGap = Look.Space.s
    static let bottom = Look.Space.s
    static let field = Look.Size.bar
    static let fieldPadding = Look.Space.m
    static let fieldLines = 1 ... 4
    /// How tall the sheet stands before what it holds is measured: its head, a line of words and two rows of controls.
    static let first = underGrabber + Look.Space.xxl + Look.Space.l + 2 * Look.Size.bar + 2 * gap + bottom
}

/// A sign-in the server drives (WIRE.md 4zk), on a sheet over the place that asked, one step at a time (owner, 25 Dec): under the
/// grabber its head, "Sign in to Claude Code", then only what is done next. Its page on its way: the step it will be, its Continue in
/// browser busy, so the sheet stands as tall before the page as with it. A code to paste, first: one sentence, the ink Continue in
/// browser (the person's own browser, which holds their accounts) and Cancel under it. Once the page was opened: the code's field
/// with the system's Paste beside it, which sends what it pastes, what the server says of the code under it (its `code_hint`), and
/// Submit, busy while it is sent, with opening the page again quiet beside it. What the server refused of the code is
/// said under the field, the field kept; a code whose sending was not confirmed offers Try again. A code to enter on the page: the code,
/// large in mono with Copy, the sentence, and Continue in browser; then it waits, saying so, the model asking about it while it shows and
/// the app is in front. Over: the server's words and Start again. Done, it goes by itself. As tall as what it holds, its
/// height and its steps eased from one to the next, standing over the keyboard. Cancel, or a swipe, cancels the sign-in; going to the browser and back keeps it, read again as the app comes back.
struct GuidedSignInSheet: View {
    let model: GuidedSignIns
    let harness: String
    let host: SignInHost
    @State private var height = GuidedSignInMeasure.first
    @State private var copied = false
    @Environment(\.look) private var look
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let flow = model.flow(of: harness)
        let busy = flow.map(Self.busy) ?? false
        VStack(alignment: .leading, spacing: GuidedSignInMeasure.gap) {
            SheetSectionHead(GuidedSignInWords.head(flow?.named ?? ""))
            if let flow { stage(of: flow).transition(.opacity) }
        }
        .animation(eased, value: flow.map(Self.step))
        .padding(.horizontal, GuidedSignInMeasure.side)
        .padding(.top, GuidedSignInMeasure.underGrabber)
        .padding(.bottom, GuidedSignInMeasure.bottom)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { tall in withAnimation(eased) { height = tall } }
        .background(Color(look.surface))
        .onChange(of: scenePhase, initial: true) { _, phase in model.front(phase == .active) }
        .task(id: model.polls) {
            guard model.polls else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: GuidedSignIns.pollEvery)
                if !Task.isCancelled { model.tick() }
            }
        }
        .task(id: model.endsAt) {
            guard let at = model.endsAt else { return }
            try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSinceNow)))
            if !Task.isCancelled { model.expiryPassed() }
        }
        .onDisappear { model.disappeared(harness, from: host) }
        .interactiveDismissDisabled(busy)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier("guided-sign-in-sheet")
    }

    /// Whether a code is on its way or being checked: the sheet is then not put away, by a swipe or by Cancel.
    private static func busy(_ flow: GuidedFlow) -> Bool {
        if case let .pasting(paste) = flow.stage { paste.busy } else { false }
    }

    /// How one step gives way to the next, and the sheet's height with it: none where the person asked for less motion.
    private var eased: Animation? {
        reduceMotion ? nil : .snappy(duration: Look.Timing.fold)
    }

    /// Which step the sheet shows: what its easing follows, so typing a code or a code's sending eases nothing.
    private static func step(_ flow: GuidedFlow) -> Int {
        switch flow.stage {
        case .starting: 0
        case .pasting: flow.opened ? 2 : 1
        case .approving: flow.opened ? 4 : 3
        case .ended: 5
        case .done: 6
        }
    }

    @ViewBuilder private func stage(of flow: GuidedFlow) -> some View {
        switch flow.stage {
        case .starting:
            Text(GuidedSignInWords.starting).sailText(.body).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            continueInBrowser(flow, busy: true)
            cancelUnder
        case let .pasting(paste):
            pasting(paste, flow: flow)
        case let .approving(device):
            approving(device, flow: flow)
        case let .ended(words):
            Text(words)
                .sailText(.body)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("guided-ended")
            footer {
                cancel
                Button(GuidedSignInWords.startAgain) { model.startAgain(harness) }
                    .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                    .accessibilityIdentifier("guided-start-again")
            }
        case .done:
            EmptyView()
        }
    }

    // MARK: A code to paste

    @ViewBuilder private func pasting(_ paste: GuidedFlow.Paste, flow: GuidedFlow) -> some View {
        if !flow.opened {
            sentence(paste.hint ?? GuidedSignInWords.paste)
            continueInBrowser(flow)
            cancelUnder
        } else {
            code(paste, flow: flow)
        }
    }

    /// The second step, once the page was opened: the code's field, what is said of the code, and its sending.
    @ViewBuilder private func code(_ paste: GuidedFlow.Paste, flow: GuidedFlow) -> some View {
        codeField(paste, flow: flow)
        if let codeHint = paste.codeHint, paste.said == nil {
            Text(codeHint).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
        }
        switch paste.said {
        case .checking?:
            HStack(spacing: Look.Space.s) {
                ProgressView().controlSize(.mini).tint(Color(look.textSecondary))
                Text(GuidedSignInWords.checking).sailText(.small).foregroundStyle(Color(look.textSecondary))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("guided-checking")
        case let .refused(words)?:
            said(words).accessibilityIdentifier("guided-refusal")
        case .unconfirmed?:
            said(paste.unconfirmedWords).accessibilityIdentifier("guided-unconfirmed")
        case nil:
            EmptyView()
        }
        HStack(spacing: GuidedSignInMeasure.buttonGap) {
            openAgain(flow).disabled(paste.busy)
            Spacer(minLength: 0)
            send(paste, flow: flow)
        }
    }

    /// The code's field: mono, nothing the keyboard corrects, capitalises or suggests, as tall as the code it holds wraps to; Return
    /// sends it (a field that wraps takes Return as a new line, which no code holds). The system's Paste beside it asks the person no
    /// leave to read what they copied, and sends what it pastes: one press from the browser back to signed in.
    private func codeField(_ paste: GuidedFlow.Paste, flow: GuidedFlow) -> some View {
        HStack(alignment: .center, spacing: GuidedSignInMeasure.buttonGap) {
            TextField("", text: Binding(get: { flow.code }, set: { typed in typing(typed) }), axis: .vertical)
                .lineLimit(GuidedSignInMeasure.fieldLines)
                .sailMono(.code)
                .foregroundStyle(Color(look.text))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.send)
                .privacySensitive()
                .disabled(paste.busy)
                .background(alignment: .leading) {
                    if flow.code.isEmpty {
                        Text(GuidedSignInWords.codePlaceholder)
                            .sailText(.body)
                            .foregroundStyle(Color(look.textTertiary))
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(GuidedSignInWords.codeField)
                .accessibilityIdentifier("guided-field")
            PasteButton(payloadType: String.self) { strings in
                guard let pasted = strings.first else { return }
                Task { @MainActor in
                    model.type(pasted, in: harness)
                    model.submit(harness)
                }
            }
            .labelStyle(.titleOnly)
            .buttonBorderShape(.roundedRectangle(radius: Look.Corner.control))
            .controlSize(.small)
            .tint(Color(look.textSecondary))
            .disabled(paste.busy)
            .accessibilityIdentifier("guided-paste")
        }
        .padding(.leading, GuidedSignInMeasure.fieldPadding)
        .padding(.trailing, Look.Space.xs)
        .padding(.vertical, Look.Space.xs)
        .frame(minHeight: GuidedSignInMeasure.field)
        .background(Color(look.field), in: RoundedRectangle(cornerRadius: Look.Corner.control))
        .overlay(RoundedRectangle(cornerRadius: Look.Corner.control).strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline))
    }

    private func typing(_ typed: String) {
        guard typed.contains(where: \.isNewline) else { return model.type(typed, in: harness) }
        model.type(typed.filter { !$0.isNewline }, in: harness)
        model.submit(harness)
    }

    /// Submit, the step's primary, busy while the code is sent or checked; Try again where its last sending was not confirmed.
    private func send(_ paste: GuidedFlow.Paste, flow: GuidedFlow) -> some View {
        let again = paste.said == .unconfirmed
        return Button {
            if again { model.tryAgain(harness) } else { model.submit(harness) }
        } label: {
            HStack(spacing: RowButtonMeasure.spinnerGap) {
                if paste.busy { ProgressView().controlSize(.mini).tint(Color(look.textTertiary)) }
                Text(paste.busy ? GuidedSignInWords.submitting : again ? GuidedSignInWords.tryAgain : GuidedSignInWords.submit)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .buttonStyle(CardButtonStyle(kind: .primary, look: look))
        .disabled(!again && !model.sends(harness))
        .accessibilityIdentifier("guided-submit")
    }

    // MARK: A code to enter on the page

    @ViewBuilder private func approving(_ device: GuidedFlow.Device, flow: GuidedFlow) -> some View {
        sentence(GuidedSignInWords.device)
        if let hint = device.hint {
            Text(hint).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: GuidedSignInMeasure.buttonGap) {
            Text(device.userCode)
                .sailMono(.code.weighted(.medium))
                .foregroundStyle(Color(look.text))
                .textSelection(.enabled)
                .privacySensitive()
                .accessibilityLabel(Text(device.userCode).speechSpellsOutCharacters())
            Spacer(minLength: 0)
            RowButton(copied ? GuidedSignInWords.copied : GuidedSignInWords.copy) { copy(device.userCode, until: flow.expiresAt) }
                .accessibilityIdentifier("guided-copy")
        }
        .padding(.leading, GuidedSignInMeasure.fieldPadding)
        .padding(.trailing, Look.Space.s)
        .frame(minHeight: GuidedSignInMeasure.field)
        .background(Color(look.field), in: RoundedRectangle(cornerRadius: Look.Corner.control))
        .overlay(RoundedRectangle(cornerRadius: Look.Corner.control).strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline))
        if flow.opened {
            HStack(spacing: Look.Space.s) {
                ProgressView().controlSize(.small).tint(Color(look.textSecondary))
                Text(GuidedSignInWords.waiting).sailText(.body).foregroundStyle(Color(look.textSecondary))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("guided-waiting")
            HStack(spacing: GuidedSignInMeasure.buttonGap) {
                openAgain(flow)
                Spacer(minLength: 0)
                cancel
            }
        } else {
            continueInBrowser(flow)
            cancelUnder
        }
    }

    /// The code copied for the page (``pasteboardOptions(until:)``).
    private func copy(_ code: String, until: Date?) {
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: code]], options: Self.pasteboardOptions(until: until))
        copied = true
    }

    /// How a code copied is put on the pasteboard: on this phone alone, never handed to the person's other devices (Universal
    /// Clipboard), and kept no longer than the sign-in lasts, where its end is known.
    static func pasteboardOptions(until: Date?) -> [UIPasteboard.OptionsKey: Any] {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
        options[.expirationDate] = until
        return options
    }

    // MARK: Parts

    private func sentence(_ words: String) -> some View {
        Text(words).sailText(.body).foregroundStyle(Color(look.text)).fixedSize(horizontal: false, vertical: true)
    }

    private func said(_ words: String) -> some View {
        Text(words).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
    }

    /// Continue in browser, the primary across the sheet: the page opened in the person's own browser; `busy`, and not pressed, while
    /// its page is on its way.
    private func continueInBrowser(_ flow: GuidedFlow, busy: Bool = false) -> some View {
        Button { open(flow) } label: {
            HStack(spacing: RowButtonMeasure.spinnerGap) {
                if busy { ProgressView().controlSize(.mini).tint(Color(look.textTertiary)) }
                Text(GuidedSignInWords.continueInBrowser).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(kind: .primary, look: look))
        .disabled(busy)
        .accessibilityIdentifier("guided-continue")
    }

    /// Cancel under a step's one primary, across the sheet as it is.
    private var cancelUnder: some View {
        Button { model.leave(harness) } label: {
            Text(GuidedSignInWords.cancel).lineLimit(1).frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(kind: .quiet, look: look))
        .accessibilityIdentifier("guided-cancel")
    }

    private func openAgain(_ flow: GuidedFlow) -> some View {
        Button(GuidedSignInWords.openAgain) { open(flow) }
            .buttonStyle(CardButtonStyle(kind: .quiet, look: look))
            .accessibilityIdentifier("guided-open-again")
    }

    private func open(_ flow: GuidedFlow) {
        guard let url = flow.url else { return }
        model.openedPage(of: harness)
        openURL(url)
    }

    private var cancel: some View {
        Button(GuidedSignInWords.cancel) { model.leave(harness) }
            .buttonStyle(CardButtonStyle(kind: .quiet, look: look))
            .disabled(model.flow(of: harness).map(Self.busy) ?? false)
            .accessibilityIdentifier("guided-cancel")
    }

    private func footer<Buttons: View>(@ViewBuilder _ buttons: () -> Buttons) -> some View {
        HStack(spacing: GuidedSignInMeasure.buttonGap) {
            Spacer(minLength: 0)
            buttons()
        }
    }
}
