import Foundation
import SailAPI

/// The demo's files' diffs (WIRE.md 4q), each file its own case, plainly a demo's: the pricing modified as the board draws it, the note
/// added, the handbook deleted, the export binary, the quote too large to diff, the README unchanged.
public enum DemoDiffs {
    public static func answer(_ path: String) -> HTTPResponse {
        let items = URLComponents(string: "https://demo.invalid" + path)?.queryItems ?? []
        let file = items.first { $0.name == "path" }?.value ?? ""
        let base = items.first { $0.name == "base" }?.value ?? "HEAD"
        guard file != "app/src/billing/quote.ts" else {
            return answered(["error": ["code": "request_too_large", "message": "Document exceeds the 2 MiB diff size limit."]], status: 413)
        }
        var diff: [String: Any] = ["path": file, "base": base, "kind": "markdown", "binary": false, "changed": true, "unified": ""]
        switch file {
        case "docs/northwind/renewal-note.md":
            let lines = ["Hi Dana,", "", "Thanks for a great year. Attached is the renewal for 2027.", "", "The new pricing holds until 31 January."]
            let hunk = ["old_start": 0, "old_count": 0, "new_start": 1, "new_count": lines.count, "lines": lines.enumerated().map { ["op": "add", "text": $1, "new_line": $0 + 1] }] as [String: Any]
            diff.merge(["status": "added", "additions": lines.count, "deletions": 0, "hunks": [hunk]]) { $1 }
        case "docs/handbook.md":
            let lines = ["# Handbook", "", "How deals are priced and renewed."]
            let hunk = ["old_start": 1, "old_count": lines.count, "new_start": 0, "new_count": 0, "lines": lines.enumerated().map { ["op": "delete", "text": $1, "old_line": $0 + 1] }] as [String: Any]
            diff.merge(["status": "deleted", "additions": 0, "deletions": lines.count, "hunks": [hunk]]) { $1 }
        case "export.bin", "package.json":
            diff.merge(["status": "modified", "binary": true, "additions": 0, "deletions": 0, "hunks": []]) { $1 }
        case "README.md":
            diff.merge(["status": "unchanged", "changed": false, "additions": 0, "deletions": 0, "hunks": []]) { $1 }
        default:
            diff.merge(["status": "modified", "additions": 4, "deletions": 2, "hunks": pricing]) { $1 }
        }
        return answered(diff, status: 200)
    }

    /// The pricing's two hunks, as the board draws them.
    private static var pricing: [[String: Any]] {
        [
        [
            "old_start": 12, "old_count": 6, "new_start": 12, "new_count": 7,
            "lines": [
                line("context", "## Renewal tiers", 12, 12), line("context", "", 13, 13), line("delete", "- Team: $18 per seat", 14, nil),
                line("delete", "- Scale: $32 per seat", 15, nil), line("add", "- Team: $20 per seat", nil, 14), line("add", "- Scale: $34 per seat", nil, 15),
                line("add", "- Scale annual: $30 per seat", nil, 16), line("context", "", 16, 17), line("context", "Discounts apply at 50 seats.", 17, 18),
            ],
        ],
        ["old_start": 40, "old_count": 2, "new_start": 41, "new_count": 3, "lines": [line("context", "## Notes", 40, 41), line("add", "Priced against Q3 actuals.", nil, 42), line("context", "", 41, 43)]],
        ]
    }

    private static func line(_ op: String, _ text: String, _ old: Int?, _ new: Int?) -> [String: Any] {
        var line: [String: Any] = ["op": op, "text": text]
        if let old { line["old_line"] = old }
        if let new { line["new_line"] = new }
        return line
    }

    private static func answered(_ body: [String: Any], status: Int) -> HTTPResponse {
        var body = body
        body["schema_version"] = 1
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return HTTPResponse(status: status, headers: ["content-type": "application/json", "seq": "5"], body: data)
    }
}
