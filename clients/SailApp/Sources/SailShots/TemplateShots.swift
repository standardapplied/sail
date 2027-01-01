import AppKit
import Foundation
import SailAPI
import SailControls
import SailLook
import SailPanels
import SailSession
import SailShell
import Synchronization

/// Settings ▸ Templates in Settings' window, never ordered in, over the shots' control plane, drawn by AppKit at 2x in both looks
/// through what the person would do: the list, none at all and unread; the new form as it opens, filled, refused and with its create
/// under way; a delete refused under its row; a template's page as it stands in each way, a verb refused, the change form, to someone
/// who may change nothing, and one that is gone.
@MainActor
enum TemplateShots {
    enum Stand: String, CaseIterable {
        case list, empty, unread
        case new, newFilled = "new-filled", newRefused = "new-refused", newBusy = "new-busy"
        case rowRefused = "row-refused"
        case ready = "page-ready", notBuilt = "page-not-built", building = "page-building", mine = "page-editing-mine", theirs = "page-editing-theirs", stale = "page-stale"
        case refused = "page-refused", change, member = "page-member", gone = "page-gone"
        case terminal = "page-terminal", ended = "page-ended"
        case saveSheet = "sheet-save", deleteSheet = "sheet-delete", discardSheet = "sheet-discard", takeOverSheet = "sheet-take-over"

        var admin: Bool {
            self != .member
        }

        var place: ConfigurePlace {
            let open: ConfigureOpened? = switch self {
            case .list, .empty, .unread, .rowRefused: nil
            case .new, .newFilled, .newRefused, .newBusy: .new
            case .ready, .refused, .change, .member: .row("backend")
            case .notBuilt, .deleteSheet: .row("mobile")
            case .building: .row("data")
            case .mine, .terminal, .ended, .saveSheet, .discardSheet: .row("web")
            case .theirs, .takeOverSheet: .row("infra")
            case .stale: .row("docs")
            case .gone: .row("retired")
            }
            return ConfigurePlace(.templates, open: open)
        }
    }

    private static let me = "p3"

    static func template(
        _ slug: String, _ name: String, admin: Bool, standing: [String: Any], channels: [String] = [], isDefault: Bool = false, description: String? = nil
    ) -> [String: Any] {
        var out: [String: Any] = [
            "slug": slug, "name": name, "is_default": isDefault, "channels": channels, "tag": "t-\(slug)",
            "repositories": [["url": "https://github.com/acme/\(slug).git", "path": slug]], "computer": ["cpu": 4, "memory": "8GB", "disk": "50GB"],
            "template": standing, "may": ["change": admin, "template": admin], "changed": ["at": ConfigureDesk.at(-86400), "by": "p1"],
        ]
        out["description"] = description
        return out
    }

    private static func standing(_ state: String, version: String? = "v4", stale: Bool = false, editing: String? = nil, extra: [String: Any] = [:]) -> [String: Any] {
        var out: [String: Any] = ["state": state, "stale": stale]
        if let version {
            out.merge(["version": version, "saved_by": "p1", "saved_at": ConfigureDesk.at(-172_800), "note": "Added the Java toolchain."]) { $1 }
        }
        if let editing { out["editing"] = ["by": editing, "since": ConfigureDesk.at(-3600), "phase": "open"] }
        return out.merging(extra) { $1 }
    }

    private static var build: [String: Any] {
        [
            "by": "p1", "started_at": ConfigureDesk.at(-240), "step": 11, "steps": 18, "step_names": [] as [String],
            "groups": [
                ("container_created", 1), ("tools_installed", 5), ("runtimes_installed", 10), ("repositories_cloned", 11), ("services_set_up", 13), ("agents_installed", 15),
                ("ready", 17),
            ].map { ["name": $0.0, "first_step": $0.1] as [String: Any] },
        ]
    }

    static func templates(admin: Bool, webEditor: String? = nil) -> [[String: Any]] {
        [
            template("company", "Standard", admin: admin, standing: standing("ready"), isDefault: true, description: "What a sandbox is made from where nothing else is chosen."),
            template("backend", "Backend Services", admin: admin, standing: standing("ready"), channels: ["c1", "c2"], description: "Shared Java and Postgres engineering environment."),
            template("web", "Web", admin: admin, standing: standing("ready", editing: webEditor ?? me), channels: ["c1"]),
            template("infra", "Infrastructure", admin: admin, standing: standing("ready", editing: "p2")),
            template("data", "Data pipelines", admin: admin, standing: standing("building", version: nil, extra: ["build": build])),
            template("docs", "Docs", admin: admin, standing: standing("ready", stale: true)),
            template("mobile", "Mobile", admin: admin, standing: standing("missing", version: nil)),
        ]
    }

    /// Who has taken web's edit over, once the stand that shows it has them do so.
    final class TakenOver: Sendable {
        private let by = Mutex<String?>(nil)

        var editor: String? {
            get { by.withLock { $0 } }
            set { by.withLock { $0 = newValue } }
        }
    }

    /// Answers the Templates reads and what each stand asks; everything else as Configure's control plane does.
    struct Desk: Transport {
        let stand: Stand
        let taken = TakenOver()
        private let rest = ConfigureDesk()

        init(_ stand: Stand) {
            self.stand = stand
        }

        func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
            let route = String(request.route.prefix { $0 != "?" })
            if route.hasPrefix("GET /v1/templates") {
                let (listed, admin) = await MainActor.run { (stand == .empty, stand.admin) }
                let editor = taken.editor
                let all = await MainActor.run { listed ? [] : TemplateShots.templates(admin: admin, webEditor: editor).map { Box($0) } }.map(\.object)
                if stand == .unread { return try answer(503, ["error": ["code": "unavailable", "message": "The server is restarting. Try again in a minute.", "field_errors": [] as [Any]]]) }
                if route == "GET /v1/templates" { return try answer(200, ["templates": all]) }
                let slug = String(route.dropFirst("GET /v1/templates/".count))
                guard let one = all.first(where: { $0["slug"] as? String == slug }) else {
                    return try answer(404, ["error": ["code": "not_found", "message": "Template '\(slug)' was not found.", "field_errors": [] as [Any]]])
                }
                return try answer(200, one)
            }
            switch route {
            case "POST /v1/templates/web/terminal:ticket":
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
                return try await rest.send(request)
            case "PUT /v1/templates/web":
                taken.editor = "p2"
                return try answer(200, await MainActor.run { Box(TemplateShots.templates(admin: true, webEditor: "p2")[2]) }.object)
            case "POST /v1/templates":
                if stand == .newBusy { await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in } }
                return try answer(409, ["error": [
                    "code": "conflict", "message": "Template 'backend' already exists.",
                    "field_errors": [["field": "slug", "message": "Template 'backend' already exists.", "remedy": "Try 'backend-2'."]],
                ]])
            case "DELETE /v1/templates/mobile":
                return try answer(409, ["error": ["code": "conflict", "message": "Template 'mobile' still backs 2 active sandboxes; delete those sandboxes first.", "field_errors": [] as [Any]]])
            case "POST /v1/templates/backend:edit":
                return try answer(409, ["error": ["code": "conflict", "message": "Ada Lovelace is saving this template. Try again when the save ends.", "field_errors": [] as [Any]]])
            default:
                return try await rest.send(request)
            }
        }

        private func answer(_ status: Int, _ body: [String: Any]) throws(SailError) -> HTTPResponse {
            let whole = body.merging(["schema_version": 1]) { $1 }
            return HTTPResponse(status: status, headers: ["seq": "1"], body: (try? JSONSerialization.data(withJSONObject: whole)) ?? Data())
        }

        func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
            try await rest.open(request)
        }
    }

    private struct Box: @unchecked Sendable {
        let object: [String: Any]

        init(_ object: [String: Any]) {
            self.object = object
        }
    }

    static func run(into folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (lookName, look) in [("light", Look.light), ("dark", Look.dark)] {
            for stand in Stand.allCases {
                try await draw(stand, look: look, to: folder.appending(path: "templates-\(stand.rawValue)-\(lookName).png"))
            }
        }
    }

    private static func draw(_ stand: Stand, look: Look, to url: URL) async throws {
        let defaults = UserDefaults(suiteName: "sail.shots.templates") ?? .standard
        defaults.removePersistentDomain(forName: "sail.shots.templates")
        let shell = ShellModel(defaults: defaults)
        (shell.look, shell.signedIn, shell.admin, shell.company) = (look, true, stand.admin, Company.named("Standard Applied"))
        let flow = AccountFlow(account: Account(authenticator: SettingsShots.NoPasskeys(), vault: SettingsShots.Vault(), on: .mac, connect: { _ in SettingsShots.AccountDesk() }), memory: SignInMemory(defaults))
        let fonts = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Fonts").standardized, titleFont = try TitleFont(directory: fonts)
        let window = SettingsWindow.made()
        window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        let settings = SettingsWindow(
            window: window, shell: shell, company: CompanyServer(), account: AccountModel(flow: flow), alerts: TerminalAlerts(defaults: defaults), defaults: defaults, look: look,
            labels: Shots.labels, titleFont: titleFont, bringForward: { _ in }
        )
        let desk = Desk(stand), store = SessionStore(client: SailClient(transport: desk, token: "shots")), pages = settings.pages
        pages.reach = { SailClient(transport: desk, token: "shots") }
        pages.now = { ConfigureDesk.now }
        pages.templates.timeZone = TimeZone(identifier: "UTC") ?? .current
        let capabilities: [Open<Capability>] = stand.admin ? [.known(.read), .known(.write), .known(.admin)] : [.known(.read), .known(.write)]
        pages.standing = { AgentsStanding(Whoami(role: .known(stand.admin ? .admin : .member), capabilities: capabilities)) }
        store.onChange = { [weak settings] changed in settings?.model.told(changed) }
        store.start()
        await ConfigureShots.until { store.me != nil }
        settings.use(store, of: "shots")
        settings.show(stand.place)
        let templates = pages.templates
        await ConfigureShots.until {
            if stand.place.opened == nil { return templates.list.map { $0.state != .reading } == true }
            if stand.place.opened == .new { return templates.list?.form != nil }
            return templates.page.map { $0.page.state != .reading } == true
        }
        // The custom size's fields stand under the form's foot at the standard height.
        if stand == .newFilled { window.setContentSize(NSSize(width: SettingsWindow.standard.width, height: 900)) }
        try templates.drawsTerminals(reaching: SailClient(transport: desk, token: "shots"), fonts: fonts)
        try await act(stand, templates, settings)
        let sheet = try asked(templates, settings, look: look)
        try await SettingsShots.write(window, under: sheet, look: look, to: url)
        templates.saveSheet?.withdraw()
        settings.question?.withdraw()
        templates.list?.form = nil
        store.stop()
    }

    /// The sheet a stand has up, as it draws it.
    private static func asked(_ templates: ConfigureTemplates, _ settings: SettingsWindow, look: Look) throws -> NSImage? {
        guard let sheet = templates.saveSheet ?? settings.question, let content = sheet.window.contentView else { return nil }
        sheet.window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        content.layoutSubtreeIfNeeded()
        let image = NSImage(size: content.bounds.size)
        image.addRepresentation(try SettingsShots.drawn(content))
        return image
    }

    private static func act(_ stand: Stand, _ templates: ConfigureTemplates, _ settings: SettingsWindow) async throws {
        switch stand {
        case .newFilled, .newRefused, .newBusy:
            guard var form = templates.list?.form else { return }
            (form.name, form.slug, form.description) = ("Backend Services", "backend", "Shared Java and Postgres engineering environment.")
            form.fields.typeURL("github.com/acme/backend", row: 0)
            form.fields.addRepo()
            form.fields.typeURL("github.com/acme/shared-libraries", row: 1)
            if stand == .newFilled { form.fields.choose(.custom) }
            templates.list?.form = form
            if stand == .newFilled { return }
            templates.list?.create()
            await ConfigureShots.until { stand == .newBusy ? templates.list?.form?.underWay == true : templates.list?.form?.underWay == false }
        case .rowRefused:
            templates.list?.delete("mobile")
            await ConfigureShots.until {
                guard case let .listed(rows)? = templates.list?.state else { return false }
                return rows.contains { $0.refusal != nil }
            }
        case .refused:
            templates.page?.edit()
            await ConfigureShots.until { templates.page?.refusal != nil }
        case .change:
            settings.model.go(to: ConfigurePlace(.templates, open: .edit("backend")))
            await ConfigureShots.until { templates.page?.form != nil }
        case .terminal:
            templates.perform(.continueEditing)
            // The terminal's loader stands once its wait is long enough to say.
            try await Task.sleep(for: .seconds(Look.Timing.skeletonDelay + Look.Timing.panel))
        case .ended:
            templates.perform(.continueEditing)
            templates.page?.makeDefault()
            await ConfigureShots.until { templates.visit == nil }
        case .saveSheet: templates.perform(.save)
        case .deleteSheet: templates.perform(.delete)
        case .discardSheet: templates.perform(.discard)
        case .takeOverSheet: templates.perform(.takeOver)
        case .list, .empty, .unread, .new, .ready, .notBuilt, .building, .mine, .theirs, .stale, .member, .gone:
            return
        }
    }
}
