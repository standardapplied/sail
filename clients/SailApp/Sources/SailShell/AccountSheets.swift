import AppKit
import SailAPI
import SailControls
import SailLook
import SailPanels

/// The Account page's sheets, over Settings' window: the question a removal asks (DESIGN-SYSTEM.md section 5, Button: Remove the
/// destructive primary of a sheet whose purpose is to remove, Cancel the default), and the Store a Key sheet of Add key and Replace,
/// which tells the model what it stored and when it went. Each takes the look the window is drawn in, up or not.
@MainActor
final class AccountSheets {
    var look: Look {
        didSet {
            question?.look = look
            loginSheet?.look = look
        }
    }

    /// The clipboard the Store a Key sheet reads and a key stored clears.
    var pasteboard = NSPasteboard.general
    /// The question up now, and the Store a Key sheet.
    private(set) var question: Sheet?
    private(set) var loginSheet: LoginSheet?
    private let titleFont: TitleFont
    private let labels: LabelFont
    private let window: @MainActor () -> NSWindow?

    init(model: AccountModel, look: Look, titleFont: TitleFont, labels: LabelFont, window: @escaping @MainActor () -> NSWindow?) {
        self.look = look
        self.titleFont = titleFont
        self.labels = labels
        self.window = window
        model.asks = { [weak self] question, answer in self?.ask(question, answer) ?? false }
        model.storesKey = { [weak self, weak model] store, client in
            guard let self, let model else { return false }
            return self.store(store, by: client, for: model)
        }
        model.clearClipboard = { [weak self] in self?.pasteboard.clearContents() }
    }

    /// The sheet up now ended as its Cancel ends it: the person it asked is signed in no longer.
    func withdraw() {
        question?.withdraw()
        loginSheet?.withdraw()
    }

    private func ask(_ asked: AccountPage.Question, _ answer: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard let window = window(), question == nil, loginSheet == nil else { return false }
        let sheet = Sheet(title: asked.title, body: asked.body, confirm: AccountWords.remove, kind: .destructivePrimary, look: look, titleFont: titleFont)
        question = sheet
        sheet.ask(on: window) { [weak self] confirmed in
            self?.question = nil
            answer(confirmed)
        }
        return true
    }

    private func store(_ asked: StoreLogin, by client: SailClient, for model: AccountModel) -> Bool {
        guard let window = window(), question == nil, loginSheet == nil else { return false }
        let width = min(LoginSheet.width, Double(window.contentLayoutRect.width) - 2 * LoginSheet.inset)
        let direction = window.contentView?.userInterfaceLayoutDirection ?? .leftToRight
        let sheet = LoginSheet(asked, width: width, direction: direction, look: look, titleFont: titleFont, mono: labels, pasteboard: pasteboard)
        sheet.send = { endpoint in
            do throws(SailError) {
                return .success(try await client.send(endpoint))
            } catch {
                return .failure(error)
            }
        }
        sheet.onStored = { [weak model] stored in model?.stored(stored, by: client) }
        sheet.onEnd = { [weak self, weak sheet, weak model] in
            guard let self, loginSheet === sheet else { return }
            loginSheet = nil
            model?.storeEnded()
        }
        loginSheet = sheet
        window.beginSheet(sheet)
        return true
    }
}
