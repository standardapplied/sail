import Foundation
import SailAPI
import Synchronization

/// The demo server's writes of skills, for frames of a skill's page, its text, its history and its attach (`-skill-save MODE`,
/// `-skill-theirs`): made, changed, rolled back, attached, taken off and deleted as the goldens of WIRE.md 4zzd AE4 record them
/// (`skill-created`, `skill-updated`, `skill-versions`, `skill-rolled-back`, `channel-skill-attached`, and each `refusal-skill-*`),
/// over the demo's skills (``DemoFoundations``). Where someone else writes a skill while its page is open (`theirs`), the first read of
/// the company's skills is followed by `foundations.changed` and every later read answers the release notes changed by Ada.
public struct DemoSkills: DemoScript {
    /// How a save answers: as the server takes it; never (the check stays busy); or refused for a slug taken, Markdown too long, or a
    /// company skill by one who is no admin.
    public enum Save: String, Sendable {
        case ok, hangs
        case slugTaken = "slug-taken"
        case tooLarge = "too-large"
        case notAdmin = "not-admin"
    }

    let save: Save
    let theirs: Bool
    /// Someone deletes the release notes once its page is open.
    let deletes: Bool
    /// Every channel holds every skill attached already, so an attach finds it there.
    let attached: Bool
    /// A delete is refused, as one by someone who is no admin is.
    let deleteFails: Bool
    private let reads = SkillReads()

    public init(save: Save = .ok, theirs: Bool = false, deletes: Bool = false, attached: Bool = false, deleteFails: Bool = false) {
        self.save = save
        self.theirs = theirs
        self.deletes = deletes
        self.attached = attached
        self.deleteFails = deleteFails
    }

    /// Someone else writes or deletes a skill while its page is open.
    private var meddles: Bool {
        theirs || deletes
    }

    /// The skill Ada changes while its page is open.
    public static let changed = "skill_demo_2"

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = request.path.split(separator: "?").first.map(String.init) ?? request.path
        let parts = path.split(separator: "/").map(String.init)
        switch (request.method, parts) {
        case (.get, ["v1", "skills"]) where meddles:
            let later = reads.next() > 1
            if deletes { return Self.json(Skills(skills: later ? DemoFoundations.skills.filter { $0.id != Self.changed } : DemoFoundations.skills)) }
            return Self.json(Skills(skills: later ? Self.afterAda : DemoFoundations.skills))
        case let (.get, route) where route.count == 4 && route[1] == "channels" && route[3] == "skills":
            return Self.json(Skills(skills: attached ? DemoFoundations.skills : []))
        case (.post, ["v1", "skills"]), (.post, ["v1", "me", "skills"]):
            return await saved(request, goldens: goldens) { Self.made(from: $0, personal: parts.count == 3) }
        case let (.put, route) where Self.skillRoute(route) != nil:
            return await saved(request, goldens: goldens) { Self.changed(Self.held(Self.skillRoute(route) ?? ""), by: $0) }
        case let (.delete, route) where Self.skillRoute(route) != nil:
            if deleteFails { return Self.refusal("refusal-skill-not-admin", goldens) }
            return HTTPResponse(status: 204, headers: ["seq": "7"], body: Data())
        case let (.get, route) where route.last == "versions":
            return Self.json(SkillVersions(versions: Self.versions(of: Self.held(route[route.count - 2]))))
        case let (.post, route) where route.last?.hasSuffix(":rollback") == true:
            return Self.json(Self.rolledBack(route))
        case let (.put, route) where route.count == 5 && route[1] == "channels" && route[3] == "skills":
            return Self.json(Self.held(route[4]))
        case let (.delete, route) where route.count == 5 && route[1] == "channels" && route[3] == "skills":
            return HTTPResponse(status: 204, headers: ["seq": "6"], body: Data())
        default:
            return nil
        }
    }

    public func told(after request: HTTPRequest) -> [[UInt8]] {
        guard meddles, request.method == .get, request.path.split(separator: "?").first == "/v1/skills", reads.count == 1 else { return [] }
        let data: [String: Any] = ["type": "foundations.changed", "channel_id": "", "object": ["kind": "skill", "id": Self.changed], "schema_version": 1]
        return [DemoServer.sse("change", id: 9, data)]
    }

    /// A write answered as `save` asks: the skill `made` of its body, or the recorded refusal.
    private func saved(_ request: HTTPRequest, goldens: DemoGoldens, made: ([String: Any]) -> Skill) async -> HTTPResponse {
        switch save {
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            return HTTPResponse(status: 503, headers: [:], body: Data())
        case .slugTaken: return Self.refusal("refusal-skill-slug-taken", goldens)
        case .tooLarge: return Self.refusal("refusal-skill-content-too-large", goldens)
        case .notAdmin: return Self.refusal("refusal-skill-not-admin", goldens)
        case .ok:
            let body = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
            return Self.json(made(body), status: request.method == .post ? 201 : 200)
        }
    }

    private static func refusal(_ name: String, _ goldens: DemoGoldens) -> HTTPResponse {
        (try? goldens.exchange(name).response) ?? HTTPResponse(status: 422, headers: [:], body: Data())
    }

    /// The skill id of `/v1/skills/{id}` or `/v1/me/skills/{id}`.
    private static func skillRoute(_ route: [String]) -> String? {
        if route.count == 3, route[1] == "skills" { return route[2] }
        if route.count == 4, route[1] == "me", route[2] == "skills" { return route[3] }
        return nil
    }

    static func held(_ id: String) -> Skill {
        let all = DemoFoundations.skills + DemoFoundations.personalSkills
        return all.first { $0.id == id } ?? all[0]
    }

    private static func made(from body: [String: Any], personal: Bool) -> Skill {
        Skill(
            id: personal ? "skill_demo_mine_new" : "skill_demo_new", slug: body["slug"] as? String ?? "", name: body["name"] as? String ?? "",
            description: body["description"] as? String, autoAttach: body["auto_attach"] as? Bool ?? false, content: body["content_md"] as? String,
            version: 1, updatedBy: DemoThreads.me, updatedByName: "Uday", updatedAt: Date()
        )
    }

    /// `skill` as `change` leaves it: a new version only where its Markdown changed (AE4).
    private static func changed(_ skill: Skill, by change: [String: Any]) -> Skill {
        let content = change["content_md"] as? String
        let version = (skill.version ?? 1) + (content == nil ? 0 : 1)
        return Skill(
            id: skill.id, slug: skill.slug, name: change["name"] as? String ?? skill.name, description: change["description"] as? String ?? skill.description,
            autoAttach: change["auto_attach"] as? Bool ?? skill.autoAttach, content: content ?? skill.content, version: version, updatedBy: DemoThreads.me,
            updatedByName: "Uday", updatedAt: Date()
        )
    }

    /// The versions of `skill`, newest first: each before the newest its Markdown with a line fewer, made by Ada a day apart.
    static func versions(of skill: Skill) -> [SkillVersion] {
        let newest = skill.version ?? 1
        let lines = (skill.content ?? "").split(separator: "\n", omittingEmptySubsequences: false)
        return (1 ... newest).reversed().map { (number: Int) -> SkillVersion in
            let kept = max(1, lines.count - (newest - number))
            let content = lines.prefix(kept).joined(separator: "\n")
            let by = number == newest ? (skill.updatedBy ?? ada) : ada
            return SkillVersion(
                skillID: skill.id, version: number, name: skill.name, description: skill.description, content: content, contentSHA256: "demo\(number)",
                createdBy: by, createdAt: Date(timeIntervalSinceNow: -86_400 * Double(newest - number + 1))
            )
        }
    }

    private static func rolledBack(_ route: [String]) -> Skill {
        let id = route.count == 6 ? route[3] : route[2]
        let skill = held(id)
        let number = Int(route.last?.split(separator: ":").first ?? "") ?? 1
        let content = versions(of: skill).first { $0.version == number }?.content ?? skill.content
        return Skill(
            id: skill.id, slug: skill.slug, name: skill.name, description: skill.description, autoAttach: skill.autoAttach, content: content,
            version: (skill.version ?? 1) + 1, updatedBy: DemoThreads.me, updatedByName: "Uday", updatedAt: Date()
        )
    }

    /// The company's skills once Ada changed the release notes: its name and its Markdown, a version on.
    private static var afterAda: [Skill] {
        DemoFoundations.skills.map { (skill: Skill) -> Skill in
            guard skill.id == changed else { return skill }
            return Skill(
                id: skill.id, slug: skill.slug, name: "Release notes for customers", description: skill.description, autoAttach: skill.autoAttach,
                content: "# Release notes\n\nSummarise user-visible changes, newest first.\nLink each to its pull request.", version: (skill.version ?? 1) + 1,
                updatedBy: ada, updatedByName: "Ada Lovelace", updatedAt: Date()
            )
        }
    }

    private static let ada = "fde_00000000000000000000000000000001"

    private static func json(_ value: some Encodable, status: Int = 200) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        let body = (try? encoder.encode(value)) ?? Data()
        return HTTPResponse(status: status, headers: ["content-type": "application/json", "seq": "3"], body: body)
    }
}

/// How many times the demo's company skills were read, across the demo server's answers.
private final class SkillReads: Sendable {
    private let held = Mutex(0)

    var count: Int {
        held.withLock { $0 }
    }

    /// One more read: how many there have been, this one counted.
    func next() -> Int {
        held.withLock { count in
            count += 1
            return count
        }
    }
}
