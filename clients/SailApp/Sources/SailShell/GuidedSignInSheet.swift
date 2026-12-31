import SailControls
import SailAPI
import SailLook
import SailPanels
import SwiftUI

/// What the Mac's sign-in sheet shows of a sign-in the server drives (``GuidedFlow``, WIRE.md 4zk), read from the model alone, so a
/// test reads it with no window: its head, what its body says, Continue in browser under the words until the page was opened, and its
/// footer's buttons. One primary at most in each state, which Return presses where it `returns`. Nil once the flow is done, when
/// the sheet goes by itself.
package struct GuidedSheetFace: Equatable {
    /// What a button of the sheet does.
    package enum Press: Equatable {
        case continueInBrowser, openAgain, submit, tryAgain, startAgain, cancel
    }

    /// A button: what it does, its title, its kind, whether it can be pressed, whether it shows its work under way, and whether
    /// Return presses it.
    package struct Control: Equatable {
        package let press: Press
        package let title: String
        package let kind: ButtonKind
        package var enabled = true
        package var busy = false
        package var returns = false

        package init(press: Press, title: String, kind: ButtonKind, enabled: Bool = true, busy: Bool = false, returns: Bool = false) {
            self.press = press
            self.title = title
            self.kind = kind
            self.enabled = enabled
            self.busy = busy
            self.returns = returns
        }
    }

    /// The body under the head.
    package enum Body: Equatable {
        /// Its page on its way.
        case starting
        /// A code to paste from the page: the instruction and the server's hint under it, the field's hint (`code_hint`), what is
        /// said of the code under the field in place of that hint (the server's refusal, or that its sending was not confirmed),
        /// whether the server is still checking a code of it, and whether the field takes keys.
        case paste(instruction: String, hint: String?, codeHint: String?, error: String?, checking: Bool, takesKeys: Bool)
        /// A code to enter on the page, which the person copies, and whether the sheet waits on the browser's approval.
        case device(instruction: String, hint: String?, userCode: String, waiting: Bool)
        /// Over, in the server's words.
        case ended(String)
    }

    package let head: String
    package let body: Body
    /// Continue in browser, the primary under the words, until the page was opened.
    package let browser: Control?
    /// The footer's quiet button at its leading end: Open the page again, once it was opened.
    package let leading: Control?
    /// The footer's buttons, Cancel first, from the leading side of their run.
    package let trailing: [Control]

    package init(head: String, body: Body, browser: Control?, leading: Control?, trailing: [Control]) {
        self.head = head
        self.body = body
        self.browser = browser
        self.leading = leading
        self.trailing = trailing
    }

    /// Whether Cancel, Escape and closing the sheet may put it away now: not while a code is on its way or being checked.
    package var cancels: Bool {
        trailing.first { $0.press == .cancel }?.enabled ?? false
    }
}

extension GuidedSheetFace {
    /// The sheet of `harness`'s sign-in as `model` holds it; nil where it holds none, or it is done.
    @MainActor
    package static func of(_ model: GuidedSignIns, _ harness: String) -> GuidedSheetFace? {
        model.flow(of: harness).flatMap { GuidedSheetFace($0, sends: model.sends(harness)) }
    }

    /// `flow` as the sheet shows it; `sends`, whether its code may be sent now (``GuidedSignIns/sends(_:)``).
    init?(_ flow: GuidedFlow, sends: Bool) {
        let head = GuidedSignInWords.head(flow.named)
        let opened = flow.opened
        let browser = opened ? nil : Control(press: .continueInBrowser, title: GuidedSignInWords.continueInBrowser, kind: .primary, returns: true)
        let openAgain = opened ? Control(press: .openAgain, title: GuidedSignInWords.openAgain, kind: .quiet) : nil
        let cancel = Control(press: .cancel, title: GuidedSignInWords.cancel, kind: .secondary)
        switch flow.stage {
        case .starting:
            self.init(head: head, body: .starting, browser: nil, leading: nil, trailing: [cancel])
        case let .pasting(paste):
            let unconfirmed = paste.said == .unconfirmed
            let error: String? = switch paste.said {
            case let .refused(words)?: words
            case .unconfirmed?: paste.unconfirmedWords
            case .checking?, nil: nil
            }
            let title = paste.sending ? GuidedSignInWords.submitting : unconfirmed ? GuidedSignInWords.tryAgain : GuidedSignInWords.submit
            let submit = Control(
                press: unconfirmed ? .tryAgain : .submit, title: title, kind: opened ? .primary : .secondary, enabled: unconfirmed ? !paste.busy : sends,
                busy: paste.busy, returns: opened
            )
            let body = Body.paste(
                instruction: GuidedSignInWords.paste, hint: paste.hint, codeHint: paste.codeHint, error: error, checking: paste.said == .checking, takesKeys: !paste.busy
            )
            let trailing = [Control(press: .cancel, title: cancel.title, kind: cancel.kind, enabled: !paste.busy), submit]
            self.init(head: head, body: body, browser: browser, leading: openAgain, trailing: trailing)
        case let .approving(device):
            let body = Body.device(instruction: GuidedSignInWords.device, hint: device.hint, userCode: device.userCode, waiting: opened)
            self.init(head: head, body: body, browser: browser, leading: openAgain, trailing: [cancel])
        case let .ended(words):
            let again = Control(press: .startAgain, title: GuidedSignInWords.startAgain, kind: .primary, returns: true)
            self.init(head: head, body: .ended(words), browser: nil, leading: nil, trailing: [cancel, again])
        case .done:
            return nil
        }
    }
}

/// The sign-in to one harness the server drives, on a sheet over the window (``AgentSignInSheets``), as the model holds it: the
/// sheet's face (``GuidedSheetFace``) drawn by ``GuidedSheetView``, its presses told to the model, and, while it is up, the model asked
/// about the flow every few seconds where it waits on the browser or a code being checked (only while the app is in front, which
/// the model knows), and once more as the flow's time runs out. Its going from the screen leaves nothing: the app hidden or the
/// window put in the Dock takes the sheet out of sight while the person signs in in the browser; the sheets that hold it
/// (``AgentSignInSheets``) say when it is put away.
struct GuidedSignInSheetView: View {
    let model: GuidedSignIns
    let harness: String
    /// Opens the page in the person's browser; puts the code shown on the pasteboard.
    let open: @MainActor (URL) -> Void
    let copy: @MainActor (String) -> Void

    var body: some View {
        if let flow = model.flow(of: harness), let face = GuidedSheetFace(flow, sends: model.sends(harness)) {
            GuidedSheetView(face: face, code: Binding(get: { flow.code }, set: { typed in model.type(typed, in: harness) }), copy: copy) { pressed in
                press(pressed, flow: flow)
            }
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
        }
    }

    private func press(_ press: GuidedSheetFace.Press, flow: GuidedFlow) {
        switch press {
        case .continueInBrowser, .openAgain:
            guard let url = flow.url else { return }
            model.openedPage(of: harness)
            open(url)
        case .submit: model.submit(harness)
        case .tryAgain: model.tryAgain(harness)
        case .startAgain: model.startAgain(harness)
        case .cancel: model.leave(harness)
        }
    }
}

/// A sign-in's sheet as its face says (``GuidedSheetFace``): its head, "Sign in to Claude Code", in the sheet's serif; where it
/// stands, Continue in browser in it until the page was opened (before the code's field, after the code to enter); and its footer under a hairline, Open the page again at its
/// leading end and Cancel and the sheet's primary at its trailing. A code to paste: the instruction and the server's hint, the code's
/// field (what is typed in mono, its placeholder in the interface's face; ⌘V pastes, Return submits) with the server's hint of the
/// code under it, or in its place what the server said of the code. A code to enter on the page: the code in mono, read to VoiceOver a
/// character at a time, with Copy, which alone puts it on the pasteboard; then Waiting for approval. Over: the server's words.
package struct GuidedSheetView: View {
    let face: GuidedSheetFace
    @Binding var code: String
    let copy: @MainActor (String) -> Void
    let press: @MainActor (GuidedSheetFace.Press) -> Void
    @State private var copied = false
    @Environment(\.look) private var look
    @Environment(\.serif) private var serif
    @Environment(\.mono) private var mono

    package init(face: GuidedSheetFace, code: Binding<String>, copy: @escaping @MainActor (String) -> Void, press: @escaping @MainActor (GuidedSheetFace.Press) -> Void) {
        self.face = face
        _code = code
        self.copy = copy
        self.press = press
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: SheetMeasure.gap) {
                Text(face.head).font(serif.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
                part
            }
            .padding(SheetMeasure.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            Hairline(.across)
            HStack(spacing: SheetMeasure.buttonGap) {
                if let leading = face.leading { button(leading) }
                Spacer(minLength: 0)
                ForEach(face.trailing, id: \.press) { control in button(control) }
            }
            .padding(SheetMeasure.footer)
        }
        .frame(width: Sheet.width)
        .background(Color(look.surfacePop))
        .accessibilityIdentifier("guided-sign-in-sheet")
    }

    @ViewBuilder private var part: some View {
        switch face.body {
        case .starting:
            working(GuidedSignInWords.starting)
        case let .paste(instruction, hint, codeHint, error, checking, takesKeys):
            words(instruction, hint: hint)
            if let browser = face.browser { button(browser) }
            Kit.TextField(text: $code, placeholder: GuidedSignInWords.codePlaceholder, helper: codeHint, error: error.map { FieldProblem($0) }, code: true, id: "guided-field")
                .disabled(!takesKeys)
                .onSubmit { press(face.trailing.last?.press ?? .submit) }
            if checking { working(GuidedSignInWords.checking).accessibilityIdentifier("guided-checking") }
        case let .device(instruction, hint, userCode, waiting):
            words(instruction, hint: hint)
            HStack(spacing: SheetMeasure.buttonGap) {
                Text(userCode)
                    .font(mono.code)
                    .foregroundStyle(Color(look.text))
                    .textSelection(.enabled)
                    .accessibilityLabel(Text(userCode).speechSpellsOutCharacters())
                    .accessibilityIdentifier("guided-user-code")
                Spacer(minLength: 0)
                Kit.Button(copied ? GuidedSignInWords.copied : GuidedSignInWords.copy, size: .small) {
                    copy(userCode)
                    copied = true
                }
                .accessibilityIdentifier("guided-copy")
            }
            if let browser = face.browser { button(browser) }
            if waiting { working(GuidedSignInWords.waiting).accessibilityIdentifier("guided-waiting") }
        case let .ended(words):
            Text(words)
                .font(.interface(.body))
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("guided-ended")
        }
    }

    private func words(_ instruction: String, hint: String?) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            Text(instruction).font(.interface(.body)).foregroundStyle(Color(look.text)).fixedSize(horizontal: false, vertical: true)
            if let hint {
                Text(hint).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func working(_ words: String) -> some View {
        HStack(spacing: Look.Space.s) {
            Kit.Spinner()
            Text(words).font(.interface(.body))
        }
        .foregroundStyle(Color(look.textSecondary))
        .accessibilityElement(children: .combine)
    }

    private func button(_ control: GuidedSheetFace.Control) -> some View {
        let role: Kit.Button.Role = control.returns ? .primaryAction : control.press == .cancel ? .cancel : .plain
        return Kit.Button(control.title, kind: control.kind, busy: control.busy, role: role) { press(control.press) }
            .disabled(!control.enabled)
            .accessibilityIdentifier("guided-\(control.press)")
    }
}
