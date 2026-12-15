import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import Testing

/// What a chat says, of every item the server writes.
@Suite struct ChatWordsTests {
    /// The calls of `page`, in order.
    static func tools(_ page: ChatPage) -> [ChatItem.Tool] {
        page.items.compactMap { item in
            guard case let .tool(tool) = item.body else { return nil }
            return tool
        }
    }

    /// The server's own call with each of `fields` in place of its own, in order.
    static func tools(_ fields: [[String: Any]]) throws -> [ChatItem.Tool] {
        try fields.map { fields in
            guard case let .tool(tool) = try written("tool", fields).body else { throw GoldenError(reason: "the server's tool is no tool") }
            return tool
        }
    }

    /// A call whose detail names nothing, or that this app cannot read, says no target; one file
    /// changed is named alone.
    @Test func aCallWithoutATargetSaysSo() throws {
        let bare: [[String: Any]] = [
            ["type": "command", "background": false], ["type": "edit", "changes": [[String: String]]()],
            ["type": "edit", "changes": [["kind": "change", "path": "a.txt", "everywhere": false, "clipped": false]]], ["type": "read"], ["type": "search", "what": "TODO"], ["type": "search", "where": "src"],
            ["type": "fetch"], ["type": "teleport"],
        ]
        let tools = try Self.tools(bare.enumerated().map { ["id": "t\($0.offset)", "detail": $0.element.merging(["clipped": false]) { $1 }] })
        #expect(tools.map { ChatWords.target($0.detail) } == ["", "", "a.txt", "", "“TODO”", "in src", "", ""])
    }

    @Test func aCallSaysWhatItActedOn() throws {
        let tools = Self.tools(try written())
        #expect(tools.map { ChatWords.target($0.detail) } == ["./gradlew test", "a.txt and 3 more", "README.md", "“TODO” in src", "https://example.com/docs", "tracker_lookup"])
    }

    /// A call's words and target, however many lines they span, come to one line: the first that is
    /// not blank, "…" after it when another follows; one line, however long, stays as it is.
    @Test func aCallOfManyLinesSaysItsFirstAndThatMoreFollow() throws {
        let tools = try Self.tools(CommandCall.all.enumerated().map { $0.element.fields(id: "t\($0.offset)").mapValues { $0 as Any } })
        #expect(tools.map { ChatWords.oneLine($0.words ?? "") } == ["python - <<'PY'…", "set -C…", CommandCall.long.words, "Check image pixel colors", "Read PNG corner pixel color"])
        #expect(tools.map { ChatWords.oneLine(ChatWords.target($0.detail)) } == [#"/bin/bash -lc "python - <<'PY'…"#, "/bin/bash -lc 'set -C…", CommandCall.long.line, #"python3 -c "…"#, #"python3 -c "…"#])
        #expect(tools.map { ChatWords.target($0.detail) } == CommandCall.all.map(\.line), "the target is no longer whole")
        #expect(CommandCall.long.words.count == 2000 && !CommandCall.long.line.contains(where: \.isNewline))
        #expect(["", "\n \n", "\n\n  ls -l\n\t\n", "ls  \r\npwd", "ls\u{2028}pwd", " ls "].map(ChatWords.oneLine) == ["", "", "  ls -l", "ls…", "ls…", " ls "])
    }
}
