import AppKit
import SailAccount
import SailAPI
import SailControls
import SailFiles
import SailLook
import SailRenderer
import SailSession
import SailTerminal
import SailTerminalView


/// Keeping the app at its control plane's release, and About Sail.
extension ShellApp {
    /// Keeps this app at the release of the control plane it is signed in to, checked at each answer of who is signed in: at
    /// launch, at each activation, and every ``updateEvery`` while the app runs. A release staged is said wherever the person is,
    /// and its Restart quits, asking first what any quit asks.
    package func follow(_ updates: AppUpdate?) {
        self.updates = updates
        updates?.onStaged = { [weak self] in self?.updateReady = $0 }
        rechecking?.cancel()
        rechecking = nil
        guard updates != nil else { return }
        rechecking = Task { [weak self, updateWait] in
            while (try? await updateWait(Self.updateEvery)) != nil {
                guard let self else { return }
                askWhoIsSignedIn()
            }
        }
    }

    /// Restart, on the toast that says a release is ready: the app quits, asking first what any quit asks, and opens again as the
    /// release staged.
    package func restart() {
        restarting = true
        terminateAgain()
    }

    /// The release staged, and the copy the app runs from, said over whichever place shows.
    func sayNews(atOnce: Bool) {
        news.show(UpdateNews.items(updateReady, translocated: translocated), atOnce: atOnce)
    }

    /// A toast of the news closed, or its time up: what it said is said no more.
    func unsay(_ id: Int) {
        if id == UpdateNews.toast { updateReady = nil }
        if id == UpdateNews.copyToast { translocated = false }
    }

    /// Check for Updates: who is signed in asked, then the release their control plane runs checked
    /// (or the check under way awaited); a release found is said by its toast, as every check's
    /// is, and up to date or not checked, why, in a sheet. One is asked at a time.
    @objc func checkForUpdates(_: Any?) {
        guard let updates, updatesOff == nil, askedForUpdates == nil else { return }
        askedForUpdates = Task { [weak self] in
            await self?.checking?.value
            await self?.flow.refresh()
            guard let self else { return }
            let outcome = await outcome(of: updates)
            askedForUpdates = nil
            say(outcome)
        }
    }

    /// Why Check for Updates is off now, nil while it is on: a build that is no release never
    /// updates itself, and signed out there is no control plane whose release to follow.
    var updatesOff: String? {
        if updates == nil { return AppUpdate.notARelease }
        if flow.standing == nil { return "Sail follows the release of the control plane you sign in to." }
        return nil
    }

    /// What a check of `updates` comes to now, as the control plane last answered who is signed in.
    func outcome(of updates: AppUpdate) async -> AppUpdate.Outcome {
        guard let standing = flow.standing else { return .failed(SignIn.signedOut.lines.joined(separator: " ")) }
        switch standing.whoami {
        case let .success(whoami):
            return await updates.check(server: whoami.version).value
        case let .failure(refusal):
            let lines = refusal.reason == .unreachable ? AccountPage.unreachable(at: standing.controlPlane.named, on: .mac) : refusal.lines(on: .mac)
            return .failed(lines.joined(separator: " "))
        }
    }

    /// What a check the person asked for came to, said.
    func say(_ outcome: AppUpdate.Outcome) {
        switch outcome {
        case let .ready(version): updateReady = version
        case let .current(version): tell("Sail \(version) is up to date", "It is the release your control plane runs.")
        case let .failed(why): tell("Sail could not check for updates", why)
        }
    }

    /// `title` and `detail` in a sheet over the window, brought to the front, with OK.
    func tell(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        told = alert
        window.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for: window)
    }

    /// About Sail: AppKit's panel, saying this build (``aboutVersion(_:)``) and, signed in, the
    /// release the control plane runs.
    @objc func showAbout(_: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: aboutOptions())
    }

    /// What About Sail's panel says beyond AppKit's own (the name, the icon, the copyright), for a
    /// bundle whose Info.plist is `info`.
    func aboutOptions(_ info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> [NSApplication.AboutPanelOptionKey: Any] {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        if let about = Self.aboutVersion(info) {
            options[.applicationVersion] = about.version
            options[.version] = about.build
        }
        if let standing = flow.standing, let server = (try? standing.whoami.get())?.version {
            let centred = NSMutableParagraphStyle()
            centred.alignment = .center
            options[.credits] = NSAttributedString(
                string: "\(standing.controlPlane.named) runs Sail \(server).",
                attributes: [.font: NSFont.interface(.label), .foregroundColor: NSColor(look.textSecondary), .paragraphStyle: centred]
            )
        }
        return options
    }

    /// What About Sail says this build is: a release by its number, its build after it; any other
    /// build by the release it comes after (CHANGELOG.md's newest, as ci/bundle writes it), its
    /// build said to be no release; nil for a bundle that names no version, leaving AppKit's own.
    static func aboutVersion(_ info: [String: Any]) -> (version: String, build: String)? {
        guard let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty else { return nil }
        let build = info["CFBundleVersion"] as? String ?? "0", release = info[AppUpdate.releaseKey] as? String ?? ""
        return release.isEmpty ? (version, "\(build), not a release") : (release, build)
    }

    /// File ▸ Download reaches the app only where neither the tree nor an open file holds the
    /// keys: there is nothing to bring, and ``validateMenuItem(_:)`` dims it under its plain name.
    @objc func downloadFiles(_: Any?) {}
}
