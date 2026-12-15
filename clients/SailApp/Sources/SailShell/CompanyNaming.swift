import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// What the window says of the company it is signed in to, and the naming of it (DESIGN-SYSTEM.md section 4): the company is the one
/// the server names in the person's read (`me.server.name`), or the server's answer to this person's naming of it while the server
/// read is still the one the answer was given over (the server pushes no new name: the next read of the person says it); `Sail` while it names none. Name this company asks for the name in
/// a sheet and sends it (`PATCH /v1/server`): Name company in flight while it is on its way; a refusal said under the name in the
/// server's words; the answer ends the sheet.
@MainActor
package final class CompanyNaming: NSObject, NSTextFieldDelegate {
    /// The person's store; another one lets go of the answer and the sheet.
    var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            answered = nil
            sheet?.withdraw()
        }
    }

    /// Sends the naming as the person signed in; nil, no one is.
    var send: @MainActor (Endpoint<Me.Server>) async throws(SailError) -> Me.Server = { _ throws(SailError) in throw .signIn(.signedOut) }
    /// The company changed: the rail and Home's panel say it again.
    var onChange: @MainActor () -> Void = {}

    /// The sheet while it asks.
    package private(set) var sheet: Sheet?
    /// The naming under way, what a test awaits.
    package private(set) var sending: Task<Void, Never>?
    /// The server's answer to the naming, and the server as read when it was asked.
    private var answered: (name: String?, over: Me.Server?)?
    var look: Look {
        didSet { sheet?.look = look }
    }

    private let titleFont: TitleFont, mono: LabelFont

    init(look: Look, titleFont: TitleFont, mono: LabelFont) {
        self.look = look
        self.titleFont = titleFont
        self.mono = mono
    }

    /// The company: the answer while the store's read of the server is the one it was given over, else the read's. What else of
    /// the person the store rewrites (a count, a channel's unread) leaves it.
    package var company: Company {
        if let answered, answered.over == store?.me?.server { return Company.named(answered.name) }
        return Company.named(store?.me?.server.name)
    }

    /// Name this company, over `window`, once at a time.
    func ask(on window: NSWindow) {
        guard sheet == nil else { return }
        let name = SailTextField(label: CompanyWords.name, placeholder: "", look: look, mono: mono)
        let asking = Sheet(title: CompanyWords.nameCompany, body: CompanyWords.about, field: name, confirm: CompanyWords.confirm, kind: .primary, look: look, titleFont: titleFont)
        name.field.delegate = self
        sheet = asking
        showConfirm()
        asking.hold(on: window, confirmed: { [weak self] in self?.confirm() }, ended: { [weak self] in
            self?.sending?.cancel()
            self?.sending = nil
            self?.sheet = nil
        })
    }

    private var typed: String {
        sheet?.field?.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func showConfirm() {
        sheet?.confirm.isEnabled = !typed.isEmpty || sending != nil
    }

    private func confirm() {
        guard let sheet, sending == nil, !typed.isEmpty else { return }
        let name = typed, over = store?.me?.server
        sheet.say(error: nil, remedy: nil, help: nil)
        sheet.confirm.fly(CompanyWords.naming)
        sheet.field?.isEnabled = false
        sending = Task { [weak self, send] in
            let answer: Result<Me.Server, SailError>
            do throws(SailError) {
                answer = .success(try await send(try Endpoint.nameServer(name)))
            } catch {
                answer = .failure(error)
            }
            guard let self, !Task.isCancelled else { return }
            sending = nil
            answered(answer, over: over)
        }
    }

    private func answered(_ answer: Result<Me.Server, SailError>, over: Me.Server?) {
        switch answer {
        case let .success(server):
            answered = (server.name, over)
            sheet?.withdraw()
            onChange()
        case let .failure(error):
            sheet?.confirm.fly(nil)
            sheet?.field?.isEnabled = true
            sheet?.say(error: error.description, remedy: nil, help: nil)
            sheet?.refit()
            showConfirm()
        }
    }

    package func controlTextDidChange(_: Notification) {
        showConfirm()
    }
}

/// What naming the company says, each once.
package enum CompanyWords {
    package static let nameCompany = "Name this company", name = "Name", confirm = "Name company", naming = "Naming"
    package static let about = "Everyone signed in to this control plane sees it on the rail."
}
