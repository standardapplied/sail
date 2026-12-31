import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// One machine's page over Compute (``RunnerPageModel``, the phone's): Compute › its name in the header with what it is after it (a
/// cloud server, the person's Mac), and at the header's end, only where the person may, Revoke: a destructive that is never filled,
/// asked first on a sheet that says what it cuts off, busy in place. Under the header what the machine says of itself, a row a fact;
/// under them why the last revoke was refused, in the server's words. One no longer listed says it is gone. Escape, or its crumb,
/// goes back to Compute.
struct MachinePageView: View {
    let compute: ConfigureCompute
    let pages: ConfigurePages
    let configure: ConfigureModel
    var body: some View {
        let machine = compute.machine
        PageFrame(Self.title(machine), detail: machine?.kind ?? "", crumb: configure.crumb) {
            if let machine, machine.revocable {
                Kit.Button(machine.revoking ? ConnectorWords.revoking : ConnectorWords.revoke, kind: .destructive, size: .small, busy: machine.revoking, action: compute.askRevoke)
                    .allowsHitTesting(!machine.revoking)
                    .disabled(compute.revoke.busy && !machine.revoking)
                    .accessibilityIdentifier(ShellIDs.configureRevoke)
            }
        } content: {
            OpenedRead(
                state: machine?.state, page: .compute, listed: FoundationWords.machines, gone: (ConnectorWords.machineGone, ConnectorWords.machineGoneSaid),
                again: pages.readAgain
            ) {
                VStack(alignment: .leading, spacing: Look.Space.m) {
                    FactRows(facts: machine?.facts ?? []).accessibilityIdentifier(ShellIDs.configureMachineFacts)
                    if let refusal = machine?.refusal {
                        Kit.InlineError(refusal).accessibilityIdentifier(ShellIDs.configureRevokeRefusal)
                    }
                }
            }
        }
        .openedPageKeys(configure)
        .accessibilityIdentifier(ShellIDs.configureOpened(.compute))
    }

    static func title(_ machine: RunnerPageModel?) -> String {
        guard let title = machine?.title, !title.isEmpty else { return FoundationWords.compute }
        return title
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
            cancelled: { configure.back() }
        )
        return FormPage(ConnectorWords.enrollMachine, crumb: configure.crumb, acts: acts, refusal: draft.refusal) {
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
/// at its end, which is the person's word that they have the token; then that it is shown once; the server's command where it gave
/// one, else the token and the address it connects to, each to copy (what holds the token concealed on the pasteboard); and that it is
/// a credential and what to do with it on that machine. Leaving any other way asks first: Sail cannot show it again.
struct EnrolledPageView: View {
    let token: RunnerTokenShown
    let done: @MainActor () -> Void
    let configure: ConfigureModel
    @Environment(\.look) private var look

    /// The server's command, the token in it masked where it is drawn; nil where the server gave none.
    var commandRow: Kit.SecretRow? {
        guard let command = token.command, let masked = token.maskedCommand else { return nil }
        return Kit.SecretRow(ConnectorWords.command, value: command, shown: masked, id: ShellIDs.enrollCommand)
    }

    var body: some View {
        FormPage(ConnectorWords.enrolled, crumb: configure.crumb, acts: FormActs(ConnectorWords.done, submit: done)) {
            Kit.FormSection(note: token.shownOnce) {
                if let commandRow {
                    commandRow
                } else {
                    Kit.SecretRow(ConnectorWords.token, value: token.token, shown: token.masked, id: ShellIDs.enrollToken)
                    if let address = token.connectURL {
                        Kit.SecretRow(ConnectorWords.connectAddress, value: address, id: ShellIDs.enrollAddress)
                    }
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
