import AppKit
import SailControls
import SailLook

/// A thread's conversation, row by row: a person's message and an agent's, the person's own as it
/// is sent, kept and refused, one author's messages grouped, a note and an answer, where the unread
/// begins, an agent speaking (under its own message too), its folded work shut and open and its
/// line under the pointer and pressed, overflow, narrow, right to left, where an agent's Markdown
/// is not yet mirrored; the note that the person's sign-in of an agent ended, with Sign in under it, under the pointer, narrow and
/// right to left, and with the line said where the agent signs in from a terminal.
@MainActor
extension GalleryEntry {
    static let messageRow = GalleryEntry(name: "message-row", title: "Conversation rows", columns: 2, specimens: messageRows)

    /// The column's widths it is shown at: a pane's, and narrow.
    static let columnWide = 520.0, columnNarrow = 280.0

    static let grace = MessageFacts.Author("Grace"), claude = MessageFacts.Author("Claude, for Ada", agent: true)
    static let answer = """
    The upload test fails when the **second** chunk lands before the first is acknowledged. Two fixes:

    1. Wait for `ack(1)` before sending chunk 2.
    2. Let the server take chunks out of order.

    The first is smaller; I've made it on `fix/upload-order`.
    """
    static let code = """
    The retry wraps the whole send:

    ```swift
    func send(_ chunk: Chunk) async throws { try await retrying(times: 3) { try await client.put(chunk, at: chunk.offset, expecting: .acknowledged(chunk.index)) } }
    ```
    """
    static let steps = MessageFacts.Steps(count: 14, worked: 372, open: true, lines: [
        .init("Read", target: "Tests/UploadTests.swift"), .init("Ran", target: "swift test --filter UploadTests", meta: "failed", failed: true),
        .init("Edited", target: "Sources/Upload/Chunks.swift", meta: "+12 −3"), .init("Ran", target: "swift test --filter UploadTests", meta: "passed"),
    ])

    static func messageRows(look: Look, mono: LabelFont) -> [Specimen] {
        func rows(
            _ label: String, _ facts: [MessageFacts], comment: Bool = false, names: [String: String] = [:], offer: NoteOffer? = nil, pose: Pose = Pose(),
            put: @escaping @MainActor ([MessageRow]) -> Void = { _ in }
        ) -> Specimen {
            conversation(label, facts, comment: comment, names: names, offer: offer, look: look, mono: mono, pose: pose, put: put)
        }
        let signedOut = MessageFacts.line("Claude Code is not signed in in Ada’s workspace. Ada signs in there in a terminal, and the next message here starts it.")
        let signIn = NoteOffer.button("Sign in", spoken: "Sign in to Claude Code")
        let failed = MessageFacts.mine(by: "Ada", at: "10:45", text: "Can you rerun it on the staging box?", sending: .failed("Not sent: the connection dropped."), grouped: false)
        let narrow = Pose(width: columnNarrow), mirrored = Pose(rightToLeft: true)
        return [
            rows("a person's message", [.said(by: grace, at: "10:42", text: "The upload test failed again on main. Can someone look?", grouped: false)]),
            rows("an agent's message", [.said(by: claude, at: "10:44", text: answer, grouped: false)]),
            rows("a comment: the agents were not given it", [.said(by: grace, at: "10:42", text: "Could Close sit apart from Files?", grouped: false)], comment: true),
            rows("a comment, narrow", [.said(by: MessageFacts.Author(names["maxi"] ?? ""), at: "10:42", text: "Could Close sit apart from Files?", grouped: false)], comment: true, pose: narrow),
            rows("a person's Markdown and a mention by name", [
                .said(by: grace, at: "10:42", text: "<@codex> **ship** it:\n\n- run `make`\n- tag the release", grouped: false),
            ], names: ["codex": "Codex"]),
            rows("one author's messages, grouped", [
                .said(by: grace, at: "10:42", text: "The upload test failed again on main.", grouped: false),
                .said(by: grace, at: "10:42", text: "Third time this week.", grouped: true),
                .said(by: claude, at: "10:44", text: "Looking at it now.", grouped: false),
            ]),
            rows("mine, sent", [.mine(by: "Ada", at: "10:45", text: "Can you rerun it on the staging box?", sending: .sent, grouped: false)]),
            rows("mine, pending", [.mine(by: "Ada", at: "10:45", text: "Can you rerun it on the staging box?", sending: .pending, grouped: false)]),
            rows("mine, not confirmed", [.mine(by: "Ada", at: "10:45", text: "Can you rerun it on the staging box?", sending: .unconfirmed, grouped: false)]),
            rows("mine, refused", [failed]),
            rows("mine, refused, Try again under the pointer", [failed]) { $0.first?.again.map { Hover.put(over: $0, true) } },
            rows("a note", [.line("The turn was cut: Sail restarted.")]),
            rows("an answer", [.line("Ada allowed it.")]),
            rows("a note that the person's sign-in ended, with Sign in", [signedOut], offer: signIn),
            rows("Sign in under the pointer", [signedOut], offer: signIn) { $0.first?.offered.map { Hover.put(over: $0, true) } },
            rows("an agent that signs in from a terminal", [signedOut], offer: .line("Codex signs in from a terminal.")),
            rows("narrow, with Sign in", [signedOut], offer: signIn, pose: narrow),
            rows("right to left, with Sign in", [signedOut], offer: signIn, pose: mirrored),
            rows("where the unread begins", [.said(by: grace, at: "10:42", text: "Read already.", grouped: false), .new, .said(by: claude, at: "10:44", text: "Not read yet.", grouped: false)]),
            rows("an agent speaking", [.speaking(by: "Claude, for Ada", text: "The upload test fails when the **second** chunk lands", grouped: false)]),
            rows("an agent speaking under its own message", [
                .said(by: claude, at: "10:44", text: "Looking at it now.", grouped: false),
                .speaking(by: "Claude, for Ada", text: "The upload test fails when the **second** chunk lands before the first is acknowledged.", grouped: true),
            ]),
            rows("its work, shut", [.steps(MessageFacts.Steps(count: 14, worked: 372))]),
            rows("its work's line under the pointer", [.steps(MessageFacts.Steps(count: 14, worked: 372))]) { $0.first?.fold.map { Hover.put(over: $0, true) } },
            rows("its work's line pressed", [.steps(MessageFacts.Steps(count: 14, worked: 372))]) { $0.first?.fold.map(press) },
            rows("its work, open", [.steps(steps)]),
            rows("a conversation", [
                .said(by: grace, at: "10:42", text: "The upload test failed again on main.", grouped: false),
                .mine(by: "Ada", at: "10:45", text: "@Claude can you look?", sending: .sent, grouped: false), .new,
                .steps(MessageFacts.Steps(count: 14, worked: 372)), .said(by: claude, at: "10:49", text: answer, grouped: false), .line("Ada allowed it."),
            ]),
            rows("overflow: unbroken words", [.said(by: MessageFacts.Author(names["maxi"] ?? ""), at: "10:42", text: "https://ci.example.com/standardapplied/sail/actions/runs/13371337/job/424242424242?check_suite_focus=true&logs=upload", grouped: false)]),
            rows("overflow: a code block", [.said(by: claude, at: "10:44", text: code, grouped: false)]),
            rows("narrow", [.said(by: MessageFacts.Author(names["maxi"] ?? ""), at: "10:42", text: "The upload test failed again on main.", grouped: false)], pose: narrow),
            rows("narrow, refused", [failed], pose: narrow),
            rows("narrow, its work open", [.steps(steps)], pose: narrow),
            rows("narrow, where the unread begins", [.new], pose: narrow),
            rows("right to left", [.said(by: grace, at: "10:42", text: "The upload test failed again on main.", grouped: false), .mine(by: "Ada", at: "10:45", text: "On it.", sending: .sent, grouped: false)], pose: mirrored),
            rows("right to left, refused", [failed], pose: mirrored),
            rows("right to left, its work open", [.steps(steps)], pose: mirrored),
            rows("right to left, speaking and unread (an agent's Markdown stays left to right: a known gap)", [.new, .speaking(by: "Claude, for Ada", text: "Looking at it now.", grouped: false)], pose: mirrored),
        ]
    }

    /// `facts` as rows one under the other, `width` wide where the pose gives none, each its own
    /// distance under the one before; laid out again once they stand in their reading direction.
    static func conversation(
        _ label: String, _ facts: [MessageFacts], comment: Bool = false, names: [String: String] = [:], offer: NoteOffer? = nil, look: Look, mono: LabelFont, pose: Pose,
        put: @escaping @MainActor ([MessageRow]) -> Void
    ) -> Specimen {
        let width = pose.width ?? columnWide, column = Flipped()
        let rows = facts.map { MessageRow($0, comment: comment, names: names, offer: offer, look: look, mono: mono) }
        rows.forEach(column.addSubview)
        let height = stack(rows, width: width)
        column.frame = NSRect(x: 0, y: 0, width: width, height: height)
        return Specimen(label: label, view: column, size: column.frame.size, rightToLeft: pose.rightToLeft) { _ in
            _ = stack(rows, width: width)
            put(rows)
        }
    }

    /// A press held on `view`'s middle, the pointer over it, as a click starts one.
    static func press(_ view: NSView) {
        Hover.put(over: view, true)
        let middle = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        guard let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: middle, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return }
        view.mouseDown(with: down)
    }

    /// `rows` laid one under the other `width` wide; their height.
    static func stack(_ rows: [MessageRow], width: Double) -> Double {
        var y = 0.0
        for (index, row) in rows.enumerated() {
            y += index == 0 ? 0 : MessageRowMeasure.above(row.facts)
            row.frame = NSRect(x: 0, y: y, width: width, height: row.fit(width))
            y += Double(row.frame.height)
        }
        return y
    }
}
