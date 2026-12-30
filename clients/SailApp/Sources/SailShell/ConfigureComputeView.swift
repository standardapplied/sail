import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// The crumb of a page opened over Compute: Compute, which goes back to its list.
@MainActor
private func computeCrumb(_ configure: ConfigureModel) -> Kit.PlaceLine.Crumb {
    Kit.PlaceLine.Crumb(FoundationWords.compute, identifier: ShellIDs.configureCrumb) { configure.backToList() }
}

/// One machine's page over Compute (``RunnerPageModel``, the phone's): Compute › its name in the header with what it is after it (a
/// cloud server, the person's Mac), and at the header's end, only where the person may, Revoke: a destructive that is never filled,
/// asked first on a sheet that says what it cuts off, busy in place. Under the header what the machine says of itself, a row a fact;
/// under them why the last revoke was refused, in the server's words. One no longer listed says it is gone. Escape, or its crumb,
/// goes back to Compute.
struct MachinePageView: View {
    let compute: ConfigureCompute
    let pages: ConfigurePages
    let configure: ConfigureModel
    @State private var arrived = false
    @Environment(\.look) private var look

    var body: some View {
        let machine = compute.machine
        PageFrame(Self.title(machine), detail: machine?.kind ?? "", crumb: computeCrumb(configure)) {
            if let machine, machine.revocable {
                Kit.Button(machine.revoking ? ConnectorWords.revoking : ConnectorWords.revoke, kind: .destructive, size: .small, busy: machine.revoking, action: compute.askRevoke)
                    .allowsHitTesting(!machine.revoking)
                    .accessibilityIdentifier(ShellIDs.configureRevoke)
            }
        } content: {
            switch machine?.state {
            case .reading?, nil:
                Kit.Loader(Array(repeating: .page(glyph: false), count: 3), waitsOn: FoundationWords.waitingOn, said: FoundationWords.reading(FoundationWords.machines), identifier: ShellIDs.configureLoader(.compute)) { arrived = true }
            case let .failed(words, again)?:
                PageNotice(title: FoundationWords.unread(FoundationWords.machines), words: words, failed: true, action: again ? FoundationWords.tryAgain : nil, press: pages.readAgain)
            case .gone?:
                PageNotice(title: ConnectorWords.machineGone, words: ConnectorWords.machineGoneSaid)
            case .shown?:
                if let machine { shown(machine).transition(Kit.arrival(arrived)) }
            }
        }
        .openedPageKeys(configure)
        .accessibilityIdentifier(ShellIDs.configureOpened(.compute))
    }

    static func title(_ machine: RunnerPageModel?) -> String {
        guard let title = machine?.title, !title.isEmpty else { return FoundationWords.compute }
        return title
    }

    @ViewBuilder private func shown(_ machine: RunnerPageModel) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            PageSection {
                ForEach(machine.facts) { fact in
                    HStack(spacing: Look.Space.m) {
                        Text(fact.title).font(.interface(.label)).foregroundStyle(Color(look.textSecondary))
                        Spacer(minLength: 0)
                        Text(fact.value).font(.digits(.label)).foregroundStyle(Color(look.text))
                    }
                    .lineLimit(1)
                    .padding(.horizontal, ListRowMeasure.mainInset)
                    .frame(maxWidth: .infinity, minHeight: ListRowMeasure.mainOneLine)
                    .accessibilityElement(children: .combine)
                }
            }
            .accessibilityIdentifier(ShellIDs.configureMachineFacts)
            if let refusal = machine.refusal {
                Kit.InlineError(refusal).accessibilityIdentifier(ShellIDs.configureRevokeRefusal)
            }
        }
    }
}

/// Enrolling a machine, as a page over Compute (``RunnerEnrollment``): Compute › Enroll a machine in the header, Cancel and the ink
/// Enroll at its end, busy in place. The form asks which kind where the person may enroll more than one (a Mac for any member who
/// writes; a cloud server too for an admin), with what the kind means under it, and the machine's name, which holds the keys as the
/// page opens. A refusal is said over the form in the server's words. Enrolled, the page shows the machine's token once
/// (``EnrolledPageView``).
struct EnrollPageView: View {
    @Bindable var enrollment: RunnerEnrollment
    let configure: ConfigureModel

    var body: some View {
        if let token = enrollment.token {
            EnrolledPageView(token: token, done: enrollment.done, configure: configure)
        } else {
            form
        }
    }

    private var form: some View {
        let draft = enrollment.draft
        let acts = FormActs(
            ConnectorWords.enroll, busy: enrollment.busy ? ConnectorWords.enrolling : nil, enabled: draft.enrolls, cancel: FormWords.cancel, submit: enrollment.submit,
            cancelled: { configure.backToList() }
        )
        return FormPage(ConnectorWords.enrollMachine, crumb: computeCrumb(configure), acts: acts, refusal: draft.refusal) {
            Kit.FormSection {
                if draft.offered.count > 1 {
                    Kit.FormField(ConnectorWords.kind, helper: RunnerEnrollDraft.said(draft.kind)) {
                        Kit.Segmented(ConnectorWords.kind, draft.offered.map { (value: $0, title: RunnerEnrollDraft.title($0)) }, chosen: $enrollment.draft.kind)
                            .accessibilityIdentifier(ShellIDs.enrollKind)
                    }
                }
                Kit.TextField(
                    ConnectorWords.name, text: $enrollment.draft.name, placeholder: RunnerEnrollDraft.namePrompt(draft.kind),
                    helper: draft.offered.count == 1 ? RunnerEnrollDraft.said(draft.kind) : nil, takesKeys: true, id: ShellIDs.enrollName
                )
            }
        }
        .accessibilityIdentifier(ShellIDs.configureOpened(.compute))
    }
}

/// A machine just enrolled: its token, shown once (``RunnerTokenShown``). Compute › Machine enrolled in the header with the ink Done
/// at its end, which is the person's word that they have the token; then that it is shown once, the token and, where the server gave
/// one, the address it connects to, each to copy (the token concealed on the pasteboard), and that it is a credential and what to do
/// with it on that machine. Leaving any other way asks first: Sail cannot show it again.
private struct EnrolledPageView: View {
    let token: RunnerTokenShown
    let done: @MainActor () -> Void
    let configure: ConfigureModel
    @Environment(\.look) private var look

    var body: some View {
        FormPage(ConnectorWords.enrolled, crumb: computeCrumb(configure), acts: FormActs(ConnectorWords.done, submit: done)) {
            Kit.FormSection(note: ConnectorWords.tokenShownOnce) {
                Kit.SecretRow(ConnectorWords.token, value: token.token, id: ShellIDs.enrollToken)
                if let address = token.connectURL {
                    Kit.SecretRow(ConnectorWords.connectAddress, value: address, secret: false, id: ShellIDs.enrollAddress)
                }
                Text(ConnectorWords.tokenIsCredential + " " + token.use)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.textTertiary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .openedPageKeys(configure)
        .accessibilityIdentifier(ShellIDs.configureOpened(.compute))
    }
}
