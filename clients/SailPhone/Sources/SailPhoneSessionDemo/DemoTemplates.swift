import Foundation
import SailAPI

/// The demo server's answers for the company's templates (`-fake-templates MODE`, `-templates-write MODE`): the recorded template
/// (`template-detail`) altered into one of each state, and what a write of one leaves, which every later read says. Its slugs:
/// `backend`, the default, current, used by the first channel; `data`, not built; `web`, building; `ml`, edited by the person; `ios`,
/// edited by Ada; `legacy`, out of date.
public actor DemoTemplates: DemoScript {
    /// What the company holds: one of each state; none; a list that cannot be read; one never answered; one of each to a person who may
    /// change none.
    public enum Mode: String, Sendable {
        case full, empty, failed, loading, member
    }

    /// How a write of a template answers: taken, never, refused in the server's words, or, the first change only, found made over by
    /// another's.
    public enum Write: String, Sendable {
        case ok, hangs, refused, stale
    }

    private let mode: Mode
    private let write: Write
    private var held: [[String: Any]]?
    private var seq = 5_000
    private var changed = false

    private static let me = "fde_00000000000000000000000000000002", ada = "fde_00000000000000000000000000000001"
    private static let at = "2026-11-11T09:00:00.656Z"

    public init(mode: Mode = .full, write: Write = .ok) {
        self.mode = mode
        self.write = write
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let parts = request.path.split(separator: "?")[0].split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[1] == "templates" else { return nil }
        if request.method == .get {
            if mode == .loading { await never() }
            if mode == .failed { return DemoFoundations.refused(503, code: "unavailable", "The server could not read the templates. Try again in a moment.") }
            guard parts.count > 2 else { return answer(["templates": templates(goldens)]) }
            return one(parts[2].removingPercentEncoding ?? parts[2], goldens: goldens)
        }
        // The route's last part: a slug, or a slug and its verb.
        let named = parts.count > 2 ? parts[2].split(separator: ":").map(String.init) : []
        if parts.count > 3 { return try? goldens.exchange(write == .refused ? "refusal-template-not-admin" : "environment-template-terminal-ticket").response }
        switch write {
        case .hangs:
            await never()
            return nil
        case .refused: return refusal(request, verb: named.count > 1 ? named[1] : nil, goldens: goldens)
        case .ok: break
        case .stale:
            if request.method == .put, !changed { return changedByAnother(named.first ?? "", goldens: goldens) }
        }
        seq += 1
        let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        guard let slug = named.first else { return created(body, goldens: goldens) }
        var all = templates(goldens)
        guard let index = all.firstIndex(where: { $0["slug"] as? String == slug }) else { return missing(slug) }
        if request.method == .delete {
            all.remove(at: index)
            held = all
            return answer(["slug": slug, "deleted": true])
        }
        var object = all[index]
        if named.count > 1 {
            var template = object["template"] as? [String: Any] ?? [:]
            switch named[1] {
            case "build": template = Self.building(by: Self.me)
            case "edit", "take-over": template["editing"] = ["by": Self.me, "phase": "open", "since": Self.at]
            case "save": (template["editing"], template["version"], template["note"], template["saved_by"]) = (nil, "v4", body["note"], Self.me)
            default: template["editing"] = nil
            }
            object["template"] = template
        } else {
            for key in ["name", "description", "repositories", "computer", "is_default"] where body[key] != nil { object[key] = body[key] }
            if object["is_default"] as? Bool == true, body["is_default"] != nil {
                for other in all.indices { all[other]["is_default"] = false }
            }
        }
        all[index] = object
        held = all
        return answer(object)
    }

    /// Ada changed it first: the change is refused over its tag, and the next read is theirs.
    private func changedByAnother(_ slug: String, goldens: DemoGoldens) -> HTTPResponse {
        changed = true
        var all = templates(goldens)
        if let index = all.firstIndex(where: { $0["slug"] as? String == slug }) { (all[index]["name"], all[index]["tag"]) = ("Backend Platform", "theirs") }
        held = all
        return DemoFoundations.refused(412, code: "precondition_failed", "The template changed since you read it.")
    }

    private func never() async {
        try? await Task.sleep(for: .seconds(3600))
    }

    private func answer(_ body: [String: Any], status: Int = 200) -> HTTPResponse {
        var body = body
        body["schema_version"] = 1
        let data = (try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)) ?? Data()
        return HTTPResponse(status: status, headers: ["content-type": "application/json", "seq": String(seq)], body: data)
    }

    private func one(_ slug: String, goldens: DemoGoldens) -> HTTPResponse {
        templates(goldens).first { $0["slug"] as? String == slug }.map { answer($0) } ?? missing(slug)
    }

    private func missing(_ slug: String) -> HTTPResponse {
        DemoFoundations.refused(404, code: "not_found", "Template '\(slug)' was not found.")
    }

    private func created(_ body: [String: Any], goldens: DemoGoldens) -> HTTPResponse? {
        guard let slug = body["slug"] as? String, var object = templates(goldens).first ?? recorded(goldens) else { return nil }
        (object["slug"], object["name"], object["description"]) = (slug, body["name"] ?? slug, body["description"])
        (object["repositories"], object["computer"]) = (body["repositories"], body["computer"])
        (object["is_default"], object["channels"], object["template"]) = (false, [String](), ["state": "missing", "stale": false])
        object["changed"] = ["at": Self.at, "by": Self.me]
        held = templates(goldens) + [object]
        return answer(object, status: 201)
    }

    private func refusal(_ request: HTTPRequest, verb: String?, goldens: DemoGoldens) -> HTTPResponse? {
        if verb != nil { return try? goldens.exchange("refusal-template-not-admin").response }
        switch request.method {
        case .delete: return DemoFoundations.refused(409, code: "conflict", "Template 'data' is referenced by 1 thread; cannot delete a template still selected on threads.")
        case .post: return field("slug", "Template 'web-app' already exists.", remedy: "Choose another short name.")
        default: return field("repositories[0].url", "Sail clones over HTTPS or SSH from a host it can reach.", remedy: "Check the address.")
        }
    }

    private func field(_ name: String, _ message: String, remedy: String) -> HTTPResponse {
        let error: [String: Any] = ["code": "conflict", "message": message, "field_errors": [["field": name, "message": message, "remedy": remedy]]]
        var response = answer(["error": error], status: 409)
        response = HTTPResponse(status: 409, headers: ["content-type": "application/json"], body: response.body)
        return response
    }

    private func recorded(_ goldens: DemoGoldens) -> [String: Any]? {
        try? goldens.exchange("template-detail").object()
    }

    private func templates(_ goldens: DemoGoldens) -> [[String: Any]] {
        if let held { return held }
        guard mode != .empty, let base = recorded(goldens) else { return [] }
        let all = [
            Self.made(base, "backend", "Backend Services", "Java and Postgres for the services.", Self.ready(), channels: [DemoCompany.recordedChannel], isDefault: true),
            Self.made(base, "data", "Data analysis", "Python, notebooks and the warehouse client.", ["state": "missing", "stale": false]),
            Self.made(base, "web", "Web app", "Node and a browser for the front end.", Self.building(by: Self.ada), channels: [DemoCompany.id(0)]),
            Self.made(base, "ml", "Model training", "CUDA and the training harness.", Self.ready(editing: Self.me)),
            Self.made(base, "ios", "Apple builds", "Xcode and the signing tools.", Self.ready(editing: Self.ada)),
            Self.made(base, "legacy", "Billing", "The billing service as it was.", Self.ready(stale: true)),
        ].map { template in
            guard mode == .member else { return template }
            var template = template
            template["may"] = ["change": false, "template": false]
            return template
        }
        held = all
        return all
    }

    private static func made(
        _ base: [String: Any], _ slug: String, _ name: String, _ description: String, _ template: [String: Any], channels: [String] = [],
        isDefault: Bool = false
    ) -> [String: Any] {
        var object = base
        (object["slug"], object["name"], object["description"]) = (slug, name, description)
        (object["channels"], object["is_default"], object["template"]) = (channels, isDefault, template)
        object["repositories"] = [["path": slug, "url": "https://github.com/acme/\(slug).git"]]
        return object
    }

    private static func ready(editing: String? = nil, stale: Bool = false) -> [String: Any] {
        var template: [String: Any] = [
            "state": "ready", "version": "v3", "stale": stale, "saved_by": ada, "saved_at": at, "note": "Added the toolchain.",
        ]
        if let editing { template["editing"] = ["by": editing, "phase": "open", "since": at] }
        return template
    }

    private static func building(by person: String) -> [String: Any] {
        let groups = [("container_created", 1), ("tools_installed", 5), ("runtimes_installed", 10), ("repositories_cloned", 11), ("ready", 17)]
        return [
            "state": "building", "stale": false,
            "build": [
                "by": person, "started_at": at, "step": 11, "steps": 18, "step_names": [String](),
                "groups": groups.map { ["name": $0.0, "first_step": $0.1] as [String: Any] },
            ] as [String: Any],
        ]
    }
}
