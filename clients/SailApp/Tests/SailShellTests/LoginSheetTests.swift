import AppKit
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailPanels
@testable import SailShell
import SwiftUI
import Testing

/// Store a Key (`login-store-mockup.html`): the sheet over the Account, from the server's recorded answers. Every stage laid out
/// whole at its width and the least window's, in both looks and right to left, nothing out of reach, one accent primary and no
/// grey; VoiceOver's names; the keys; and through the Account, a key pasted and stored said under the keys, a refusal and no
/// answer said in place with the field cleared, Escape sends nothing, the name asked only where the person has a login of the
/// harness, and the clipboard cleared only while it still holds the key. The value is an obvious fake held by no property,
/// default or word of the app.
///
/// One test at a time: each waits on the one main actor every AppKit test shares for the recorded
/// answers, within a bound of the clock, while the sweeps beside it (every stage at both widths, both
/// looks, both directions) hold that actor in long stretches.
@MainActor @Suite(.serialized) struct LoginSheetTests {
    init() {
        ExitWatch.install()
    }

    static let pasted = "sk-ant-api03-login-sheet-tests-fake"
    static let least = 480.0 - 2 * LoginSheet.inset

    /// The model for Claude Code, as the Account's Add Key makes it from the harnesses the server knows, the person's logins as
    /// `logins` recorded.
    static func model(logins: String = "logins") throws -> StoreLogin {
        let known = try Endpoint.knownAgents.decode(HTTPResponse(status: 200, headers: [:], body: try Exchange("agents").body)).agents
        let listed = try Endpoint.logins.decode(HTTPResponse(status: 200, headers: [:], body: try Exchange(logins).body)).logins
        let claude = try #require(known.first { $0.name == "claude-code" })
        return try #require(StoreLogin(claude.declaration, logins: listed, address: "http://127.0.0.1:7979"))
    }

    /// The model at each stage the page draws, by name.
    static func stages() throws -> [(name: String, model: StoreLogin)] {
        let clipboard = StoreLogin.Clipboard(count: 1, text: nil)
        var filled = try model()
        filled.typed(holdsSomething: true)
        var storing = filled
        _ = storing.store(pasted, clipboard: clipboard)
        var named = try model(logins: "logins-no-default")
        named.typed(holdsSomething: true)
        var naming = named
        naming.changeName()
        var refusedName = named
        _ = refusedName.store(pasted, clipboard: clipboard)
        refusedName.answered(try answer("refusal-invalid-request-login-name"), clipboard: 1)
        var shown: [(String, StoreLogin)] = [("empty", try model()), ("filled", filled), ("storing", storing), ("the name asked", named), ("naming", naming), ("the name refused", refusedName)]
        for golden in ["refusal-invalid-request-login-lines", "refusal-invalid-request-login-characters", "refusal-invalid-request-login-long", "refusal-invalid-request-login-empty"] {
            var refused = storing
            refused.answered(try answer(golden), clipboard: 1)
            shown.append((golden, refused))
        }
        var unreached = storing
        unreached.answered(.failure(.unreachable("Could not connect to the server.")), clipboard: 1)
        shown.append(("unreached", unreached))
        return shown
    }

    static func answer(_ golden: String) throws -> Result<LoginStored, SailError> {
        let exchange = try Exchange(golden)
        do throws(SailError) {
            return .success(try Endpoint.storeLogin(pasted, kind: "api-key", harness: "claude-code", name: "default").decode(HTTPResponse(status: exchange.status, headers: [:], body: exchange.body)))
        } catch {
            return .failure(error)
        }
    }

    /// `model`'s sheet `width` wide in `look`, shown on screen, not attached.
    static func sheet(_ model: StoreLogin, width: Double = LoginSheet.width, look: Look = .light, rightToLeft: Bool = false) throws -> LoginSheet {
        let sheet = LoginSheet(
            model, width: width, direction: rightToLeft ? .rightToLeft : .leftToRight, look: look, titleFont: try TitleFont(directory: LookTests.fonts),
            mono: try LabelFont(directory: LookTests.fonts), pasteboard: NSPasteboard(name: NSPasteboard.Name("sail.tests.\(UUID().uuidString)"))
        )
        sheet.orderFront(nil)
        return sheet
    }

    // MARK: The sheet

    /// Each stage at 420 pt and at the least window's width, left to right and right to left: as
    /// wide as asked, nothing out of reach, every word whole; one accent fill, Store, on or off;
    /// no tint, no grey; the error ink only on a refusal; a refusal under the field it is about; the
    /// key's field and an editable name never in the sheet together.
    @Test(arguments: [Look.light, .dark])
    func eachStageIsWholeInReachAndCalm(_ look: Look) throws {
        var faults: [String] = []
        for (name, model) in try Self.stages() {
            for width in [LoginSheet.width, Self.least] {
                for rightToLeft in [false, true] {
                    let sheet = try Self.sheet(model, width: width, look: look, rightToLeft: rightToLeft)
                    defer { sheet.orderOut(nil) }
                    let scene = "\(name) at \(width) pt\(rightToLeft ? " right to left" : "")"
                    let content = try #require(sheet.contentView)
                    if !near(content.frame.width, width) { faults.append("\(scene): \(content.frame.width) pt wide") }
                    faults += FilesReach.outOfReach(in: content).map { "\(scene): \($0)" }
                    let count = CalmTests.Count(marks(in: content))
                    let refused: String? = switch model.stage {
                    case let .refused(said): said
                    case let .naming(said): said
                    default: nil
                    }
                    if count.accent != 0 || count.inverse + count.offPrimary != 1 || count.neutral != 0 || (count.error > 0) != (refused != nil) {
                        faults.append("\(scene): \(count)")
                    }
                    if let said = refused {
                        let shown = sheet.field.superview == nil ? sheet.name?.error : sheet.field.error
                        if shown != said { faults.append("\(scene): the refusal is not under its field") }
                    }
                    if sheet.field.superview != nil, sheet.name?.superview != nil { faults.append("\(scene): the key and an editable name are shown together") }
                    let naming: Bool = if case .naming = model.stage { true } else { false }
                    if naming != (sheet.field.superview == nil) { faults.append("\(scene): the key's field is \(naming ? "shown while naming" : "missing")") }
                    let primary = naming ? sheet.done : sheet.store
                    let start = Double(primary.alignmentRect(forFrame: primary.frame).minX), end = Double(primary.alignmentRect(forFrame: primary.frame).maxX)
                    let wanted = rightToLeft ? start : width - end
                    if abs(wanted - SheetMeasure.footer) > 0.5 { faults.append("\(scene): \(primary.title) is \(wanted) pt from the trailing edge") }
                }
            }
        }
        #expect(faults.isEmpty, "\(faults.count) faults, the first: \(faults.prefix(20).joined(separator: "\n"))")
    }

    /// VoiceOver names the sheet by its title, the field as the harness's key with the help as its
    /// description, Store as storing the harness's key and Storing while it runs, and a refusal as
    /// the field's error.
    @Test func voiceOverNamesWhatThePageSays() throws {
        let stages = try Self.stages()
        let empty = try Self.sheet(stages[0].model)
        defer { empty.orderOut(nil) }
        #expect(empty.title == "Store a Claude Code key")
        #expect(empty.field.field.accessibilityLabel() == "Claude Code API key" && empty.field.field.accessibilityHelp() == "Create an API key in the Claude Console.")
        #expect(empty.field.field is NSSecureTextField, "the key is typed into a field that shows it")
        #expect(empty.store.accessibilityLabel() == "Store Claude Code key" && !empty.store.isEnabled)
        let storing = try Self.sheet(stages[2].model)
        defer { storing.orderOut(nil) }
        #expect(storing.store.accessibilityLabel() == "Storing" && !storing.store.isEnabled && !storing.field.isEnabled)
        let refused = try Self.sheet(try #require(stages.first { $0.name == "refusal-invalid-request-login-lines" }).model)
        defer { refused.orderOut(nil) }
        #expect(refused.field.field.accessibilityHelp() == "A key is one line: paste only the key.")
    }

    /// Store keeps its key, so its key's room, while it is off (nothing pasted yet, or storing): it
    /// keeps its width and Cancel its place whichever stage the sheet is in.
    @Test func storeKeepsItsWidthWhileItIsOff() throws {
        let stages = try Self.stages()
        let sheets = try stages.prefix(3).map { try Self.sheet($0.model) }
        defer { sheets.forEach { $0.orderOut(nil) } }
        #expect(sheets.map { $0.store.isEnabled } == [false, true, false], "the stages are not empty, filled and storing")
        #expect(sheets.allSatisfy { $0.store.keyEquivalent == "\r" && $0.store.arrangement().hint != nil }, "Store gave up its key or its room while off")
        let first = (sheets[0].store.frame, sheets[0].cancel.frame)
        #expect(sheets.allSatisfy { $0.store.frame == first.0 && $0.cancel.frame == first.1 }, "Store changed width or Cancel moved: \(sheets.map { ($0.store.frame, $0.cancel.frame) })")
    }

    /// No word the sheet shows, its heading and its quiet line included, takes a click: only its
    /// fields do. A selectable label clicked became the first responder, its words redrawn by the
    /// field editor in the field's own font and colour.
    @Test func noWordOfTheSheetTakesAClick() throws {
        var faults: [String] = []
        for (name, model) in try Self.stages() {
            let sheet = try Self.sheet(model)
            defer { sheet.orderOut(nil) }
            let words = Support.found(NSTextField.self, in: try #require(sheet.contentView)).filter { !$0.isEditable }
            faults += words.filter(\.isSelectable).map { "\(name): “\($0.stringValue)”" }
        }
        #expect(faults.isEmpty, "these take a click: \(faults.joined(separator: "\n"))")
    }

    /// What the sheet shows takes a click in the turn it is made, before any display pass.
    @Test func whatTheSheetShowsTakesAClickAtOnce() throws {
        var faults: [String] = []
        for (name, model) in try Self.stages() {
            let sheet = try Self.sheet(model)
            defer { sheet.orderOut(nil) }
            let controls: [NSView] = ([sheet.cancel, sheet.store, sheet.done, sheet.field.field, sheet.name?.field, sheet.change] as [NSView?]).compactMap(\.self).filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
            faults += controls.compactMap { FilesReach.missesAClick($0).map { "\(name): \($0)" } }
        }
        #expect(faults.isEmpty, "\(faults.joined(separator: "\n"))")
    }

    /// The keys start in the field; Tab goes field, Change, Cancel, Store and round; Change puts the
    /// key away, its value with it, Tab then going name, Cancel, Done, Return in the name is Done
    /// and the key comes back holding the keys; Return in the key stores, Store's key is Return,
    /// Escape cancels.
    @Test func theKeysGoAsThePageSays() throws {
        let sheet = try Self.sheet(try Self.model(logins: "logins-no-default"))
        defer { sheet.orderOut(nil) }
        let name = try #require(sheet.name), change = try #require(sheet.change)
        #expect(sheet.initialFirstResponder === sheet.field.field && name.superview == nil)
        #expect(sheet.field.field.nextKeyView === change && change.nextKeyView === sheet.cancel && sheet.cancel.nextKeyView === sheet.store && sheet.store.nextKeyView === sheet.field.field)
        #expect(sheet.store.keyEquivalent == "\r" && sheet.cancel.keyEquivalent.isEmpty && change.accessibilityLabel() == "Change name")
        sheet.send = { _ in .failure(.unreachable("not here")) }
        let editor = NSTextView()
        Self.paste(into: sheet)
        Support.press(change)
        #expect(sheet.field.superview == nil && Self.cleared(sheet) && name.superview != nil && sheet.model.stage == .naming(refused: nil), "Change left the key in the sheet")
        #expect(name.field.nextKeyView === sheet.cancel && sheet.cancel.nextKeyView === sheet.done && sheet.done.nextKeyView === name.field)
        #expect(sheet.done.keyEquivalent == "\r" && sheet.store.keyEquivalent.isEmpty && sheet.store.isHidden && !sheet.done.isHidden)
        #expect(sheet.control(name.field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(sheet.field.superview != nil && name.superview == nil && sheet.model.stage == .empty, "Return in the name was not Done")
        #expect(sheet.field.help == "Paste the key again.", "the key Change put away is not asked again")
        Self.paste(into: sheet)
        #expect(sheet.control(sheet.field.field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(Self.cleared(sheet) && sheet.model.stage == .storing, "Return in the key did not store")
        var ended = 0
        sheet.onEnd = { ended += 1 }
        #expect(sheet.control(sheet.field.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        sheet.cancelOperation(nil)
        #expect(ended == 1, "Escape ended the sheet \(ended) times")
        #expect(!sheet.control(sheet.field.field, textView: editor, doCommandBy: #selector(NSResponder.moveLeft(_:))))
    }

    // MARK: Through the Account

    /// What the person signed in already holds, as the Account reads it on its first showing.
    static let read = ["whoami", "passkeys", "agents", "preferences"]

    /// uday signed in, the Account's page and its sheets over a key window, the control plane answering as recorded, the
    /// person's logins as `logins` and a store answered as `stored`; row `row`'s `action` run, once the sheet is up.
    static func asked(
        logins: String = "logins", stored: [Exchange] = [], look: Look = .light, row: String = "Claude Code", action: String = "Add key", over transport: (RecordedServer) -> any Transport = { $0 }
    ) async throws -> (pane: AccountShown, window: KeyWindow, server: RecordedServer, sheet: LoginSheet) {
        let server = RecordedServer(try (Self.read + [logins]).map { try Exchange($0) } + stored)
        let model = AccountModelTests.model(remembering: "uday", transport(server), lasts: AccountModelTests.month)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        let shell = ShellModel(defaults: Support.defaults())
        shell.look = look
        window.contentView = NSHostingView(rootView: AccountPageView(shell: shell, account: model, alerts: TerminalAlerts(defaults: Support.defaults())).environment(\.mono, MonoFaces(try LabelFont(directory: LookTests.fonts))))
        let sheets = AccountSheets(model: model, look: look, titleFont: try TitleFont(directory: LookTests.fonts), labels: try LabelFont(directory: LookTests.fonts)) { [weak window] in window }
        sheets.pasteboard = NSPasteboard(name: NSPasteboard.Name("sail.tests.\(UUID().uuidString)"))
        let pane = AccountShown(model: model, sheets: sheets)
        await model.flow.refresh()
        await model.loading?.value
        let found = try #require(model.keyList.first { $0.title == row && AccountModelTests.offers($0).contains(action) }, "no \(row) row offers \(action): \(model.text)")
        if action == AccountWords.remove { model.remove(found.id) } else { model.store(found.id) }
        try #require(await Support.until { window.attachedSheet is LoginSheet }, "\(action) opened no sheet: \(model.text)")
        let sheet = try #require(window.attachedSheet as? LoginSheet)
        try #require(pane.loginSheet === sheet)
        return (pane, window, server, sheet)
    }

    /// The sheet's field holds nothing: said as a fact, so no failure prints what it holds.
    static func cleared(_ sheet: LoginSheet) -> Bool {
        sheet.field.field.stringValue.isEmpty
    }

    /// The key pasted into the sheet's field, as a paste changes it.
    static func paste(_ value: String = pasted, into sheet: LoginSheet) {
        sheet.field.field.stringValue = value
        sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: sheet.field.field))
    }

    /// Whether `pane` says `line` as one line of its own.
    static func says(_ line: String, in pane: AccountShown) -> Bool {
        pane.text.split(separator: "\n").contains(Substring(line))
    }

    /// The usual case: the sheet over the Account asks no name; Store is off until the key is pasted; with it up, one accent fill
    /// is on screen, the sheet's Store. Stored, the field is empty at once, the one request held the key in its body; the sheet
    /// goes, the Account says the store in one line under the keys and asks the keys again. The key is in no default and no word
    /// the app shows.
    @Test(.timeLimit(.minutes(1))) func aKeyStoredIsSaidUnderTheKeysAndTheKeysAskedAgain() async throws {
        let (pane, window, server, sheet) = try await Self.asked(stored: [try Exchange("login-replaced")])
        defer { window.orderOut(nil) }
        #expect(sheet.name == nil && !sheet.store.isEnabled)
        Self.paste(into: sheet)
        let underSheet = CalmTests.Count(marks(in: window))
        #expect(underSheet.accent == 0 && underSheet.inverse + underSheet.offPrimary == 1, "the window with the sheet up draws \(underSheet): one primary on screen, the sheet's Store")
        #expect(sheet.store.isEnabled)
        let listed = await server.requests.filter { $0.route == "GET /v1/logins" }.count
        Support.press(sheet.store)
        #expect(Self.cleared(sheet), "the field kept the key while it was sent")
        try #require(await Support.until { window.attachedSheet == nil && pane.loginSheet == nil && Self.says("Stored “default”.", in: pane) }, "the Account never said the store: \(pane.text)")
        await pane.acting?.value
        await pane.loading?.value
        let puts = await server.requests.filter { $0.method == .put }
        #expect(puts.count == 1 && puts.first?.path == "/v1/logins/claude-code/default")
        let body = try #require(puts.first?.body)
        let sent = try JSONSerialization.jsonObject(with: body) as? [String: String] == ["kind": "api-key", "value": Self.pasted]
        #expect(sent, "the request's body is not the kind and the key")
        #expect(await server.requests.filter { $0.route == "GET /v1/logins" }.count == listed + 1, "the keys were not asked again")
        #expect(Self.says("Stored “default”.", in: pane), "the store is not said in one line of its own: \(pane.text)")
        let inDefaults = String(describing: UserDefaults.standard.dictionaryRepresentation()).contains(Self.pasted)
        let said = pane.text.contains(Self.pasted) || Driverless.words(window.contentView).contains(Self.pasted)
        #expect(!inDefaults && !said, "the key is in the defaults or in what the app says")
    }

    /// How the server answers the key stored beside a default being made the one in use.
    enum Use: CaseIterable {
        case answered, unreachable, refused
    }

    static let notUsed = "Start uses the old key; store “work” again."

    /// A key stored beside a key the person already has is made the one in use (`:use`), the store said once it is. Where that is
    /// not done, not answered or refused (the key removed meanwhile), the line says the one same plain sentence of what that
    /// leaves and what to do, never the server's words.
    @Test(arguments: Use.allCases)
    func aKeyStoredBesideAnotherBecomesTheOneInUse(_ use: Use) async throws {
        let answers: [Exchange] = switch use {
        case .answered: [try Exchange("login-used")]
        case .unreachable: []
        case .refused: [try Exchange("refusal-not-found-login")]
        }
        let (pane, window, server, sheet) = try await Self.asked(logins: "logins-no-default", stored: [try Exchange("login-stored-beside-the-default")] + answers)
        defer { window.orderOut(nil) }
        #expect(sheet.model.name == "work", "the second key is named \(sheet.model.name)")
        Self.paste(into: sheet)
        Support.press(sheet.store)
        try #require(await Support.until { window.attachedSheet == nil && pane.loginSheet == nil }, "the sheet never went: \(pane.text)")
        await pane.acting?.value
        await pane.loading?.value
        let asked = await server.requests.map(\.route).filter { $0.hasPrefix("POST ") || $0.hasPrefix("PUT ") }
        #expect(asked == ["PUT /v1/logins/claude-code/work", "POST /v1/logins/claude-code/work%3Ause"], "asked \(asked)")
        if use == .answered {
            #expect(Self.says("Stored “work”.", in: pane) && !pane.text.contains(Self.notUsed), "\(pane.text)")
        } else {
            #expect(Self.says(Self.notUsed, in: pane) && !Self.says("Stored “work”.", in: pane), "the line says \(pane.text)")
        }
    }

    /// Someone else signs in while the key stored beside another is being made the one in use: once it is, nothing is said of it
    /// to them.
    @Test func aKeyMadeTheOneInUseOnceSomeoneElseSignedInIsSaidToNoOne() async throws {
        var held: Held?
        let (pane, window, _, sheet) = try await Self.asked(logins: "logins-no-default", stored: [try Exchange("login-stored-beside-the-default"), try Exchange("login-used")]) { server in
            let made = Held(server, holding: "work%3Ause")
            held = made
            return made
        }
        defer { window.orderOut(nil) }
        let holding = try #require(held)
        Self.paste(into: sheet)
        Support.press(sheet.store)
        try #require(await Support.until { holding.routes.contains("POST /v1/logins/claude-code/work%3Ause") }, "no :use was sent: \(holding.routes)")
        let ana = SignedIn(
            controlPlane: AccountFlowTests.plane, fde: "ana", until: Date(timeIntervalSinceNow: 3600),
            whoami: .success(Whoami(fde: "ana", name: "ana", displayName: "Ana", role: .known(.member), capabilities: []))
        )
        pane.flow.show(ana)
        holding.release()
        await pane.acting?.value
        #expect(!pane.text.contains("Stored “work”.") && !pane.text.contains(Self.notUsed), "ana is told of uday's key: \(pane.text)")
    }

    /// The clipboard still holding exactly the key once stored is cleared, and the line says so;
    /// one that changed meanwhile is left alone, and the line says nothing of it.
    @Test(arguments: [true, false])
    func theClipboardIsClearedOnlyWhileItStillHoldsTheKey(_ unchanged: Bool) async throws {
        let (pane, window, _, sheet) = try await Self.asked(stored: [try Exchange("login-stored")])
        defer { window.orderOut(nil) }
        pane.pasteboard.clearContents()
        pane.pasteboard.setString(Self.pasted, forType: .string)
        Self.paste(into: sheet)
        let stored = try Exchange("login-stored"), pasteboard = pane.pasteboard
        sheet.send = { endpoint in
            if !unchanged {
                pasteboard.clearContents()
                pasteboard.setString(Self.pasted, forType: .string)
            }
            do throws(SailError) {
                return .success(try endpoint.decode(HTTPResponse(status: stored.status, headers: [:], body: stored.body)))
            } catch {
                return .failure(error)
            }
        }
        Support.press(sheet.store)
        try #require(await Support.until { window.attachedSheet == nil && pane.loginSheet == nil })
        await pane.acting?.value
        let line = "Stored “default”." + (unchanged ? " Clipboard cleared." : "")
        #expect(Self.says(line, in: pane), "the Account says \(pane.text)")
        let left = pane.pasteboard.string(forType: .string) == (unchanged ? nil : Self.pasted)
        #expect(left, unchanged ? "the clipboard still holds the key" : "the clipboard changed meanwhile was cleared")
    }
}

extension LoginSheetTests {
    /// A refusal is the server's sentence under the field, the field cleared and holding the keys,
    /// Store off and the sheet up; the Account says no store.
    @Test func aRefusalIsSaidUnderTheFieldWhichIsClearedAndHoldsTheKeys() async throws {
        let (pane, window, _, sheet) = try await Self.asked(stored: [try Exchange("refusal-invalid-request-login-lines")])
        defer { window.orderOut(nil) }
        Self.paste(Self.pasted + "\n" + Self.pasted, into: sheet)
        Support.press(sheet.store)
        try #require(await Support.until { sheet.field.error != nil }, "no refusal was said")
        #expect(sheet.field.error == "A key is one line: paste only the key." && Self.cleared(sheet))
        #expect(sheet.firstResponder === sheet.field.field || (sheet.firstResponder as? NSText)?.delegate === sheet.field.field, "the keys are not in the field: \(String(describing: sheet.firstResponder))")
        #expect(!sheet.store.isEnabled && window.attachedSheet === sheet && pane.loginSheet === sheet && !pane.text.contains("Stored"))
        Self.paste(into: sheet)
        #expect(sheet.field.error == nil && sheet.store.isEnabled, "pasting again kept the refusal")
        sheet.withdraw()
    }

    /// No answer: nothing was stored, said with the control plane's name, the field cleared.
    @Test func noAnswerSaysNothingWasStored() async throws {
        let (_, window, _, sheet) = try await Self.asked()
        defer { window.orderOut(nil) }
        Self.paste(into: sheet)
        Support.press(sheet.store)
        try #require(await Support.until { sheet.field.error != nil })
        #expect(sheet.field.error == "Can't reach 127.0.0.1:7979. Nothing was stored." && Self.cleared(sheet))
        sheet.withdraw()
    }

    /// Escape, and Cancel, send nothing and clear the field; the Account is left as it was, its sheet gone.
    @Test(arguments: [true, false])
    func escapeAndCancelSendNothing(_ escape: Bool) async throws {
        let (pane, window, server, sheet) = try await Self.asked(stored: [try Exchange("login-stored")])
        defer { window.orderOut(nil) }
        let before = pane.text
        Self.paste(into: sheet)
        if escape { sheet.cancelOperation(nil) } else { Support.press(sheet.cancel) }
        #expect(window.attachedSheet == nil && Self.cleared(sheet) && pane.loginSheet == nil)
        #expect(await server.requests.filter { $0.method == .put }.isEmpty, "a cancelled sheet sent the key")
        #expect(pane.text == before, "the Account changed under a cancelled sheet: \(pane.text)")
    }

    /// With a Claude Code login that is not the default, `work` is suggested as words beside the one
    /// they have, never in an editable field beside the key; Change names it, Done returns to the
    /// key, and the store names it; a name breaking the rule names it again, the refusal under it,
    /// the key's field put away and empty.
    @Test func theNameIsAskedWhereThePersonHasALoginOfTheHarness() async throws {
        let refused = try Exchange("refusal-invalid-request-login-name")
        let (_, window, server, sheet) = try await Self.asked(logins: "logins-no-default", stored: [refused])
        defer { window.orderOut(nil) }
        let name = try #require(sheet.name, "no name was asked of a person with a Claude Code login")
        let said = Driverless.words(sheet.contentView)
        #expect(name.superview == nil && said.range(of: #"Name\s+work\s"#, options: .regularExpression) != nil && said.contains("you already have “home”"), "\(said)")
        Support.press(try #require(sheet.change))
        name.field.stringValue = "Work"
        sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: name.field))
        Support.press(sheet.done)
        #expect(Driverless.words(sheet.contentView).range(of: #"Name\s+Work\s"#, options: .regularExpression) != nil && name.superview == nil)
        Self.paste(into: sheet)
        Support.press(sheet.store)
        try #require(await Support.until { name.error != nil })
        #expect(name.error == refused.said && name.superview != nil && sheet.field.superview == nil && Self.cleared(sheet))
        #expect(!sheet.done.isEnabled, "Done is on with the refused name unchanged")
        name.field.stringValue = "work"
        sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: name.field))
        #expect(sheet.done.isEnabled && name.error == nil, "a new name kept Done off or its refusal")
        #expect(await server.requests.filter { $0.method == .put }.map(\.path) == ["/v1/logins/claude-code/Work"])
        sheet.withdraw()
    }

    /// A change of look while the sheet asks reaches all of it.
    @Test func aChangeOfLookReachesTheSheet() async throws {
        let (pane, window, _, sheet) = try await Self.asked()
        defer { window.orderOut(nil) }
        pane.look = .dark
        #expect(sheet.look == .dark)
        let kept = Support.keptLightAnywhere(try #require(window.contentView))
        #expect(kept.isEmpty, "kept the light look: \(kept)")
        sheet.withdraw()
    }
}

extension Exchange {
    /// The sentence this recorded refusal says.
    var said: String? {
        try? (JSONSerialization.jsonObject(with: body) as? [String: Any]).flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
    }
}

extension LoginSheetTests {
    /// Cancel while storing, then the store succeeds: the Account says so, and the clipboard still holding the key is cleared and
    /// said.
    @Test func aStoreAnsweredAfterTheSheetEndedIsSaidAndClearsTheClipboard() async throws {
        let (pane, window, _, sheet) = try await Self.asked()
        defer { window.orderOut(nil) }
        pane.pasteboard.clearContents()
        pane.pasteboard.setString(Self.pasted, forType: .string)
        Self.paste(into: sheet)
        let stored = try Exchange("login-stored"), gate = Gate()
        sheet.send = { endpoint in
            await gate.wait()
            do throws(SailError) {
                return .success(try endpoint.decode(HTTPResponse(status: stored.status, headers: [:], body: stored.body)))
            } catch {
                return .failure(error)
            }
        }
        Support.press(sheet.store)
        sheet.cancelOperation(nil)
        #expect(window.attachedSheet == nil && sheet.model.stage == .storing)
        gate.open()
        try #require(await Support.until { if case .stored = sheet.model.stage { true } else { false } }, "the store never answered")
        try #require(await Support.until { Self.says("Stored “default”. Clipboard cleared.", in: pane) }, "the Account says \(pane.text)")
        await pane.acting?.value
        #expect(pane.pasteboard.string(forType: .string) == nil, "the clipboard said cleared still holds the key")
    }
}

/// The Account's model and its sheets, as a test of the sheets reads them.
@MainActor final class AccountShown {
    let model: AccountModel
    let sheets: AccountSheets

    init(model: AccountModel, sheets: AccountSheets) {
        self.model = model
        self.sheets = sheets
    }

    var text: String {
        model.text
    }

    var flow: AccountFlow {
        model.flow
    }

    var acting: Task<Void, Never>? {
        model.acting
    }

    var loading: Task<Void, Never>? {
        model.loading
    }

    var loginSheet: LoginSheet? {
        sheets.loginSheet
    }

    var pasteboard: NSPasteboard {
        sheets.pasteboard
    }

    var look: Look {
        get { sheets.look }
        set { sheets.look = newValue }
    }
}

/// The Account's sheets over a window: Remove asks in the library's sheet, Remove its destructive primary and Cancel the default;
/// a question or the Store a Key sheet up takes the window's new look.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AccountSheetsTests {
    init() {
        ExitWatch.install()
    }

    @Test func removingAPasskeyAsksWithCancelTheDefault() async throws {
        let (pane, window, _, _) = try await LoginSheetTests.asked()
        defer { window.orderOut(nil) }
        try #require(pane.loginSheet).withdraw()
        let phone = try AccountModelTests.row("Sail for iPhone", in: pane.model.passkeyList)
        #expect(pane.model.remove(phone.id))
        let sheet = try #require(pane.sheets.question)
        #expect(sheet.title.stringValue == "Remove the passkey “Sail for iPhone”?" && sheet.body.stringValue.hasPrefix("It stops signing you in"))
        #expect(sheet.cancel.isDefault && !sheet.confirm.isDefault && sheet.confirm.kind == .destructivePrimary && sheet.confirm.title == "Remove")
        #expect(window.attachedSheet === sheet.window)
        sheet.withdraw()
        await pane.acting?.value
        #expect(pane.sheets.question == nil && pane.model.asked == nil)
    }

    @Test func aSheetUpTakesTheNewLook() async throws {
        let (pane, window, _, sheet) = try await LoginSheetTests.asked()
        defer { window.orderOut(nil) }
        pane.look = .dark
        #expect(sheet.look == .dark, "the Store a Key sheet kept the light look")
        sheet.withdraw()
        #expect(pane.loginSheet == nil && pane.model.storing == nil)
        let phone = try AccountModelTests.row("Sail for iPhone", in: pane.model.passkeyList)
        pane.model.remove(phone.id)
        let question = try #require(pane.sheets.question)
        pane.look = .light
        #expect(question.look == .light, "the question kept the dark look")
        question.withdraw()
        await pane.acting?.value
    }
}

/// A sheet's words and buttons, found in its view tree.
@MainActor enum Driverless {
    static func words(_ view: NSView?) -> String {
        guard let view else { return "" }
        return (((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.map { words($0) }).joined(separator: " ")
    }
}
