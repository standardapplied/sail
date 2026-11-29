import AppKit
import SailChat
import SailTerminal
import SailWorkbench

/// The window's sign-in sheet, drawn from ``WorkbenchView/signIns``: shown for its workspace, a
/// terminal of the harness's own sign-in begun for each run, the first link a run prints opened in
/// the browser once, and the run's end told back; put away, its session ended, once the sign-in
/// closes.
extension WorkbenchView {
    /// The sign-in changed: the sheet follows it.
    func signInChanged() {
        guard let state = signIns.sheet else { return closeSignIn() }
        if let sheet = signInSheet, sheet.run == state.run { return sheet.show(state) }
        guard let terminal = signInTerminal(state) else { return signIns.cancel() }
        if let sheet = signInSheet {
            let ended = sheet.terminal
            sheet.replace(terminal)
            ended.end()
        } else {
            openSignIn(state, terminal: terminal)
        }
        signInSheet?.show(state)
        terminal.begin()
    }

    private func openSignIn(_ state: SignInFlow.Sheet, terminal: TerminalPane) {
        let width = min(SignInSheet.width, Double(window?.frame.width ?? .infinity) - 2 * SignInSheet.inset)
        let sheet = SignInSheet(state, terminal: terminal, width: width, look: look, titleFont: titles)
        sheet.onCancel = { [weak self] in self?.signIns.cancel() }
        sheet.onRetry = { [weak self] in self?.signIns.retry() }
        sheet.onOpen = { [weak self] in
            guard let self, let link = signIns.sheet?.link else { return }
            openSignInPage(link)
        }
        signInSheet = sheet
        window?.beginSheet(sheet)
    }

    /// A terminal of `state`'s harness's own sign-in in its workspace, whose end, while it is the
    /// sheet's, is told to the sign-in; nil when it cannot be made, no one signed in.
    private func signInTerminal(_ state: SignInFlow.Sheet) -> TerminalPane? {
        let start = AgentStart.signIn(state.workspace.harness, display: state.display)
        guard let pane = try? terminal(.signIn(start, in: state.workspace.place), start: .open, points: SignInSheet.points) else { return nil }
        pane.onEvent = { [weak self] view, event in
            guard case .phase(.ended) = event, let self, signInSheet?.terminal === view else { return }
            Task { await self.signIns.ended() }
        }
        pane.terminal.onOutput = { [weak self, weak pane] in
            guard let self, let link = pane?.terminal.firstSecureLink, signIns.printed(link) else { return }
            openSignInPage(link)
        }
        return pane
    }

    /// The sheet put away and its session ended: a sign-in that finished ended it already.
    private func closeSignIn() {
        guard let sheet = signInSheet else { return }
        signInSheet = nil
        sheet.terminal.end()
        window?.endSheet(sheet)
    }
}
