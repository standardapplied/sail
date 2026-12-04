import AppKit
import SailChat
import SailTerminal
import SailWorkbench

/// The window's sign-in sheet, drawn from ``WorkbenchView/signIns``: shown for its workspace, a
/// terminal of the harness's own sign-in begun for each run, the first link on its harness's own
/// host a run finishes printing opened in the browser once, and the run's end told back; put away,
/// its session ended, once the sign-in closes.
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
        let width = min(SignInSheet.width(about: terminal.terminal), Double(window?.frame.width ?? .infinity) - 2 * SignInSheet.inset)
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

    /// A terminal of `state`'s harness's own sign-in in its workspace, whose end is told to the
    /// sign-in as its run's; nil when it cannot be made, no one signed in.
    private func signInTerminal(_ state: SignInFlow.Sheet) -> TerminalPane? {
        let start = AgentStart.signIn(state.workspace.harness, display: state.display)
        guard let pane = try? terminal(.signIn(start, in: state.workspace.place), start: .open, points: SignInSheet.points, kept: true) else { return nil }
        let run = state.run
        pane.onEvent = { [weak self] _, event in
            guard case let .phase(.ended(end)) = event, let self else { return }
            Task { await self.signIns.ended(run: run, succeeded: end == .ended("exited(0)")) }
        }
        pane.terminal.onOutput = { [weak self, weak pane] in
            guard let self, let link = signIns.printed({ pane?.terminal.finishedAddresses ?? [] }) else { return }
            openSignInPage(link)
        }
        return pane
    }

    /// The sheet put away and its session ended at once, never left to its bound: a sign-in that
    /// finished ended it already.
    private func closeSignIn() {
        guard let sheet = signInSheet else { return }
        signInSheet = nil
        sheet.terminal.end()
        window?.endSheet(sheet)
    }

    /// The window closes or Sail quits: the sign-in up is cancelled, its session ended at once;
    /// the end under way, which a quit waits for, nil with no sign-in up.
    func endSignIn() -> Task<EndOutcome, Never>? {
        guard let sheet = signInSheet else { return nil }
        signIns.cancel()
        return sheet.terminal.end()
    }
}
