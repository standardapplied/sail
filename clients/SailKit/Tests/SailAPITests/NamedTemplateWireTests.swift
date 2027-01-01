import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The named templates' calls and what the kit makes of their answers (WIRE.md 4zzb). `GET`, `POST` and the list are recorded
/// (`ChannelWireTests`, `wire-next/templates`); every other answer here is the recorded template altered, as the server's
/// `TemplatesRouter` shapes it (BACKEND-GAPS AQ4).
@Suite struct NamedTemplateWireTests {
    private static let size = EnvironmentChange.Size(cpu: 4, memory: "8GB", disk: "50GB")

    private static func sent<Answer>(_ endpoint: Endpoint<Answer>) -> (line: String, body: String?, ifMatch: String?) {
        let request = endpoint.request
        return ("\(request.method.rawValue) \(request.path)", request.body.map { String(decoding: $0, as: UTF8.self) }, request.headers["If-Match"])
    }

    private static func template(_ object: [String: Any]) throws -> SandboxTemplate {
        try Endpoint.namedTemplate("backend").decode(try TemplateWire.answer(object, seq: 2))
    }

    @Test func eachCallSpellsItsRouteAndBody() throws {
        #expect(Self.sent(Endpoint.namedTemplate("web")) == ("GET /v1/templates/web", nil, nil))
        #expect(Self.sent(Endpoint.deleteTemplate("web")) == ("DELETE /v1/templates/web", nil, nil))
        #expect(Self.sent(try Endpoint.createTemplate(NewTemplate(slug: "web"))) == ("POST /v1/templates", #"{"slug":"web"}"#, nil))
        #expect(Self.sent(try Endpoint.createTemplate(NewTemplate(slug: "web", isDefault: true))).body == #"{"is_default":true,"slug":"web"}"#)
        let asks: [(TemplateAsk, String, String?)] = [
            (.build, "build", nil), (.edit, "edit", nil), (.save(note: "Linters."), "save", #"{"note":"Linters."}"#), (.discard, "discard", nil),
            (.takeOver(from: TemplateWire.ada), "take-over", #"{"from":"\#(TemplateWire.ada)"}"#),
        ]
        for (ask, action, body) in asks {
            #expect(Self.sent(try Endpoint.namedTemplate(ask, slug: "web")) == ("POST /v1/templates/web:\(action)", body, nil))
        }
        #expect(Self.sent(try Endpoint.namedTemplateTerminalTicket("web", open: true)) == ("POST /v1/templates/web/terminal:ticket", #"{"open":true}"#, nil))
        #expect(Self.sent(try Endpoint.namedTemplateTerminalTicket("web", session: "s1")).body == #"{"session":"s1"}"#)
    }

    /// The tag covers the repositories and size alone, and the server refuses a change of them without it; a name or the default
    /// is sent over none.
    @Test func aChangeSendsOnlyWhatChangesAndItsTagOnlyWithTheDefinition() throws {
        let named = Self.sent(try Endpoint.changeTemplate("web", TemplateChange(name: "Web", description: ""), tag: "abc"))
        #expect(named == ("PUT /v1/templates/web", #"{"description":"","name":"Web"}"#, nil))
        #expect(Self.sent(try Endpoint.changeTemplate("web", TemplateChange(makesDefault: true), tag: "abc")).body == #"{"is_default":true}"#)
        let sized = Self.sent(try Endpoint.changeTemplate("web", TemplateChange(computer: Self.size), tag: "abc"))
        #expect(sized == ("PUT /v1/templates/web", #"{"computer":{"cpu":4,"disk":"50GB","memory":"8GB"}}"#, "abc"))
        #expect(TemplateChange().isEmpty && !TemplateChange(name: "x").changesDefinition && TemplateChange(repositories: []).changesDefinition)
    }

    @Test func aTemplateIsReadWithAllTheListAndADeleteSay() throws {
        let read = try Self.template(try TemplateWire.object(
            standing: TemplateWire.standing("ready", version: "v2", stale: true, editing: TemplateWire.ada), channels: ["c1"], isDefault: true
        ))
        #expect(read.slug == "backend" && read.isDefault && read.channels == ["c1"] && read.tag == "6514c668f00d")
        #expect(read.may == SandboxTemplate.May(change: true, template: true) && read.computer?.cpu == 4 && read.repositories.map(\.path) == ["backend"])
        #expect(read.template?.version == "v2" && read.template?.stale == true && read.template?.editing?.by == TemplateWire.ada)
        #expect(read.createdAt != nil && read.changed?.by == TemplateWire.ada)
        #expect(try Endpoint.deleteTemplate("web").decode(try TemplateWire.deleted("web", seq: 3)) == TemplateDeleted(slug: "web", deleted: true))
    }

    @Test func aRefusalIsReadWithItsFieldsAndRemedy() throws {
        let taken = try TemplateWire.refused(409, "conflict", "Template 'web' already exists.", fields: [["field": "slug", "message": "Taken.", "remedy": "Try 'web-2'."]])
        #expect(throws: SailError.refused(Refusal(code: .known(.conflict), message: "Template 'web' already exists.", fieldErrors: [FieldError(field: "slug", message: "Taken.", remedy: "Try 'web-2'.")]))) {
            try Endpoint.createTemplate(NewTemplate(slug: "web")).decode(taken)
        }
        let stale = try TemplateWire.refused(412, "precondition_failed", "The Environment changed since you read it.")
        #expect(throws: SailError.refused(Refusal(code: .known(.preconditionFailed), message: "The Environment changed since you read it."))) {
            try Endpoint.namedTemplate("web").decode(stale)
        }
    }

    /// What is offered of a template follows what the server would take, as a channel's does.
    @Test func whatIsOfferedFollowsWhereItStands() throws {
        func offers(_ standing: [String: Any], me: String = TemplateWire.bob, sized: Bool = true) throws -> TemplateOffers {
            try Self.template(try TemplateWire.object(standing: standing) { if !sized { $0["computer"] = nil } }).offers(me: me)
        }
        #expect(try offers(TemplateWire.standing("missing")) == TemplateOffers(build: true))
        #expect(try offers(TemplateWire.standing("missing"), sized: false) == .none)
        #expect(try offers(TemplateWire.standing("ready", version: "v1")) == TemplateOffers(edit: true))
        #expect(try offers(TemplateWire.standing("ready", version: "v1", stale: true)) == TemplateOffers(build: true, edit: true))
        #expect(try offers(TemplateWire.standing("building", version: "v1")) == .none)
        #expect(try offers(TemplateWire.standing("unavailable")) == .none)
        #expect(try offers(TemplateWire.standing("ready", version: "v1", editing: TemplateWire.bob)) == TemplateOffers(continueEditing: true))
        #expect(try offers(TemplateWire.standing("ready", version: "v1", editing: TemplateWire.ada)) == TemplateOffers(takeOver: true))
        #expect(try offers(TemplateWire.standing("ready", version: "v1", editing: TemplateWire.ada, phase: "saving")) == .none)
        let refused = try Self.template(try TemplateWire.object(standing: TemplateWire.standing("missing")) { $0["may"] = ["change": true, "template": false] })
        #expect(refused.offers(me: TemplateWire.bob) == .none)
    }

    // MARK: The form

    private static func read(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> SandboxTemplate {
        try template(try TemplateWire.object("backend", change))
    }

    @Test func aNewTemplateSendsWhatWasTypedAndNothingBlank() throws {
        var form = TemplateForm()
        #expect(!form.saves && !form.edited && form.send() == nil)
        form.slug = " web "
        form.fields.typeURL("github.com/acme/web.git", row: 0)
        #expect(form.saves && form.edited)
        let sent = form.send()
        #expect(sent == .create(NewTemplate(slug: "web", repositories: [.init(url: "https://github.com/acme/web.git", path: "web")], computer: Self.size)))
        #expect(form.underWay && !form.saves && form.send() == nil)
    }

    @Test func aChangeSendsOnlyTheEditedPartsOverTheTagRead() throws {
        var form = TemplateForm(try Self.read())
        #expect(!form.saves && !form.edited && form.change.isEmpty)
        form.name = "Backends"
        #expect(form.send() == .change(TemplateChange(name: "Backends"), tag: "6514c668f00d"))
        var sized = TemplateForm(try Self.read())
        sized.fields.choose(.large)
        sized.description = "  "
        #expect(sized.send() == .change(TemplateChange(description: "", computer: .init(cpu: 8, memory: "16GB", disk: "100GB")), tag: "6514c668f00d"))
        var blank = TemplateForm(try Self.read())
        blank.name = " "
        #expect(blank.send() == nil && blank.problems[.name] != nil && !blank.underWay)
    }

    /// A template with no size cannot be built, so a save of one sends the size the form shows.
    @Test func aTemplateWithNoSizeIsGivenTheOneShown() throws {
        var form = TemplateForm(try Self.read { $0["computer"] = nil })
        #expect(form.saves && !form.edited)
        #expect(form.send() == .change(TemplateChange(computer: Self.size), tag: "6514c668f00d"))
    }

    @Test func aRefusalStandsUnderTheFieldItNamesAndAStaleSaveKeepsTheEdits() throws {
        var form = TemplateForm(try Self.read())
        form.name = "Backends"
        form.fields.typeURL("nope", row: 0)
        _ = form.send()
        form.refuse(.refused(Refusal(code: .known(.invalidRequest), message: "No.", fieldErrors: [
            FieldError(field: "name", message: "Too long."), FieldError(field: "repositories[0].url", message: "Not a URL."),
        ])))
        #expect(!form.underWay && form.problems[.name] == FieldProblem("Too long.") && form.fields.urlsRefused[0] == FieldProblem("Not a URL.") && form.fields.refused.isEmpty)
        form.name = "Backend"
        #expect(form.problems[.name] == nil)
        _ = form.send()
        form.refuse(.refused(Refusal(code: .known(.conflict), message: "In use.")))
        #expect(form.fields.refused == ["In use."])
        _ = form.send()
        let theirs = try Self.read { ($0["tag"], $0["name"]) = ("newer", "Theirs") }
        form.outdated(by: theirs)
        #expect(form.theirs == theirs && form.name == "Backend")
        guard case let .change(_, tag)? = form.send() else { return #expect(Bool(false), "sent nothing") }
        #expect(tag == "newer")
        form.rest()
        form.startOver()
        #expect(form.name == "Theirs" && form.base == theirs && form.theirs == nil && !form.edited)
    }
}
