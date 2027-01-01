import Foundation
import SailAPI

/// Named templates as a test plays them: the server's recorded `template-detail`, altered only where a test needs another template,
/// state or channel, as no answer of a template built or edited is recorded yet (BACKEND-GAPS AQ4).
public enum TemplateWire {
    public static let ada = "fde_00000000000000000000000000000001", bob = "fde_00000000000000000000000000000002"

    /// Where a template stands, as `template` says it.
    public static func standing(
        _ state: String, version: String? = nil, stale: Bool = false, editing: String? = nil, phase: String = "open"
    ) -> [String: Any] {
        var out: [String: Any] = ["state": state, "stale": stale]
        out["version"] = version
        out["editing"] = editing.map { ["by": $0, "since": "2026-11-11T09:00:00.656Z", "phase": phase] }
        return out
    }

    /// The recorded template as `slug`, `change` applied over it.
    public static func object(
        _ slug: String = "backend", standing: [String: Any]? = nil, channels: [String] = [], isDefault: Bool = false,
        _ change: (inout [String: Any]) -> Void = { _ in }
    ) throws -> [String: Any] {
        let recorded = try Exchange("template-detail", in: "wire")
        var body = try JSONSerialization.jsonObject(with: recorded.body) as? [String: Any] ?? [:]
        body["schema_version"] = nil
        body["slug"] = slug
        if slug != "backend" { body["name"] = slug.capitalized }
        body["channels"] = channels
        body["is_default"] = isDefault
        if let standing { body["template"] = standing }
        change(&body)
        return body
    }

    public static func answer(_ object: [String: Any], seq: Int, status: Int = 200) throws -> HTTPResponse {
        HTTPResponse(status: status, headers: ["seq": String(seq)], body: try JSONSerialization.data(withJSONObject: object.merging(["schema_version": 1]) { $1 }))
    }

    public static func list(_ templates: [[String: Any]], seq: Int) throws -> HTTPResponse {
        try answer(["templates": templates], seq: seq)
    }

    public static func deleted(_ slug: String, seq: Int) throws -> HTTPResponse {
        try answer(["deleted": true, "slug": slug], seq: seq)
    }

    /// A refusal shaped as the server's error body.
    public static func refused(_ status: Int, _ code: String, _ message: String, fields: [[String: String]] = []) throws -> HTTPResponse {
        let error: [String: Any] = ["code": code, "message": message, "field_errors": fields]
        return HTTPResponse(status: status, body: try JSONSerialization.data(withJSONObject: ["error": error, "schema_version": 1]))
    }
}
