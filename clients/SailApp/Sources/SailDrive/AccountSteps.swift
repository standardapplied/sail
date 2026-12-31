import AppKit
import ImageIO
import SailAccount
import SailAPI
import SailControls
import SailLook
import SailShell
import SailTestPasskey
import SailVT

/// The drive's steps on the account: they act through the welcome's and the Account pane's own
/// fields and buttons, and read what they say. No step's detail holds a ticket or a token.
extension Driver {
    func performAccount(_ step: Step) async -> (Bool, String)? {
        let welcome = shell.welcome
        if let place = step.select {
            return await show(place)
        }
        if let state = step.welcomeShows {
            return welcomeShows(state)
        }
        if let address = step.address {
            if welcome.welcome.screen != .address, let chip = welcome.shownChip { chip.change.performClick(nil) }
            welcome.addressField.field.stringValue = address
            return (welcome.welcome.screen == .address, said)
        }
        if let typed = step.typeTicket {
            if welcome.welcome.screen == .back { welcome.toEnroll.performClick(nil) }
            welcome.ticketField.field.stringValue = typed
            return (welcome.welcome.screen == .ticket, said)
        }
        if let shown = step.rail {
            return await railReads(shown, within: step.seconds ?? 5)
        }
        if let answer = step.passkey {
            guard let chosen = SoftwarePasskey.Answer(rawValue: answer) else { return (false, "no passkey answer \(answer)") }
            passkey.answer(chosen)
            return (true, "")
        }
        if let lines = step.exactly {
            let found = await waitUntil(step.seconds ?? 10) { !self.shell.flow.busy && self.shown.split(separator: "\n").map(String.init) == lines }
            return (found, said)
        }
        if let text = step.pane {
            let found = await waitUntil(step.seconds ?? 10) { !self.shell.flow.busy && self.shown.contains(text) }
            return (found, said)
        }
        return nil
    }

    /// `place` shown as a person shows it: "account" as the account's menu shows it, in Settings, a destination ("home", "inbox", "terminals") by
    /// its control on the rail, pressed; signed out, "welcome" shows the welcome again, as the account's menu's Sign in does.
    private func show(_ place: String) async -> (Bool, String) {
        let channels = shell.channels
        if place == "account" {
            shell.account(.account)
            let shown = await waitUntil(5) { self.settingsParts == [ConfigurePage.account.title] }
            return (shown, "Settings is at \(settingsParts)")
        }
        if place == "welcome" {
            channels.showWelcome()
            return (channels.welcomes && !shell.welcome.isHidden, "the window shows \(placeSaid)")
        }
        guard let destination = Destination(rawValue: place) else { return (false, "no place \(place) on the rail") }
        let (pressed, said) = await press(ShellIDs.destination(destination), within: 5)
        guard pressed else { return (false, said) }
        let shown = await waitUntil(5) { !channels.isHidden && self.shell.model.chosen == destination }
        return (shown, "the window shows \(placeSaid)")
    }

    /// Where the window is, as the place line says it, or the welcome.
    var placeSaid: String {
        shell.currentPlace.map { shell.words(of: $0).joined(separator: " / ") } ?? "the welcome"
    }

    /// The rail's controls offered, by their identifiers' last part, in the rail's order, `shown` wanted: found in the window's
    /// accessibility tree, once its next pass has made them.
    private func railReads(_ shown: [String], within seconds: Double) async -> (Bool, String) {
        let ids = [ShellIDs.company] + Destination.allCases.map(ShellIDs.destination) + [ShellIDs.account]
        let offered = { ids.filter { self.element($0) != nil }.map { String($0.split(separator: ".").last ?? "") } }
        let says = await waitUntil(seconds) { offered() == shown }
        return (says, "the rail offers \(offered()); \(shown) wanted")
    }

    /// The welcome in one of its states, as the page's frames draw it (sail.example.com, Mara), for
    /// the frames of each; "none" puts back the screen this Mac's memory chooses.
    private func welcomeShows(_ state: String) -> (Bool, String) {
        guard state != "none" else {
            shell.welcome.reset()
            return (true, shell.welcome.text)
        }
        guard let plane = try? ControlPlane(address: "sail.example.com") else { return (false, "no server") }
        let mara = RememberedSignIn(handle: "mara", name: "Mara Quill")
        var welcome = Welcome(plane: nil, person: nil, on: .mac)
        shell.welcome.addressField.field.stringValue = plane.named
        switch state {
        case "welcome": break
        case "connecting": welcome.began(.connecting)
        case "unreachable": welcome.refused(AccountRefusal(.unreachable("Could not connect to the server."), at: plane, step: .reaching))
        case "enroll": welcome.reached(plane, person: nil)
        case "creating", "signing-after-enrolling", "ticket-refused", "cancelled-creating", "cancelled-after-enrolling":
            welcome.reached(plane, person: nil)
            let afterEnrolling = ["signing-after-enrolling", "cancelled-after-enrolling"].contains(state)
            welcome.began(afterEnrolling ? .signingAfterEnrolling(handle: "mara") : .creating)
            let forbidden = Refusal(code: .known(.forbidden), message: "Enrollment ticket is invalid or expired.")
            if state == "ticket-refused" { welcome.refused(AccountRefusal(.refused(forbidden), at: plane, step: .enrolling)) }
            if state.hasPrefix("cancelled-") { welcome.refused(AccountRefusal(.cancelled, signingIn: afterEnrolling, at: plane)) }
        case "back", "signing-in", "cancelled", "ended":
            welcome.reached(plane, person: mara)
            if state == "signing-in" { welcome.began(.signingIn) }
            if state == "cancelled" { welcome.refused(AccountRefusal(.cancelled, signingIn: true, at: plane)) }
            if state == "ended" { welcome.ended(on: Date(timeIntervalSince1970: 1_795_608_000)) }
        default: return (false, "no welcome state named \(state)")
        }
        shell.welcome.show(welcome)
        shell.showWork()
        return (!shell.welcome.isHiddenOrHasHiddenAncestor, shell.welcome.text.replacingOccurrences(of: "\n", with: " | "))
    }

    /// What the welcome says while no one is signed in, else the Account pane.
    private var shown: String {
        shell.flow.standing == nil ? shell.welcome.text : shell.account.text
    }

    /// What is shown, as one line.
    private var said: String {
        "it says: " + shown.replacingOccurrences(of: "\n", with: " | ")
    }

    /// `view` drawn by its layer into an sRGB bitmap at twice its size.
    static func drawn(_ view: NSView) -> CGContext? {
        view.display()
        let scale = 2
        let width = Int(view.bounds.width) * scale, height = Int(view.bounds.height) * scale
        guard width > 0, height > 0, let layer = view.layer, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        if layer.isGeometryFlipped {
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
        }
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        layer.render(in: context)
        return context
    }

    /// The window's content as a PNG, for the owner to judge the look and for a failed step.
    func windowImage() -> Data? {
        guard let content = front.contentView, let image = Self.drawn(content)?.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
