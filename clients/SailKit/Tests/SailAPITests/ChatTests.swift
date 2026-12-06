import Foundation
@testable import SailAPI
import SailKitTestSupport
import Synchronization
import Testing

/// A chat as the server writes it: every item of each golden log decoded whole, each type and each
/// field a case of this app's, a type it does not know kept by its name, a known one whose body does
/// not read kept as undecodable naming its seq; an ended sign-in and a refusal said through the one
/// check; the agents route's forms and chat; and the person's preference.
@Suite(.timeLimit(.minutes(1))) struct ChatTests {
    static func page(_ exchange: Exchange) throws -> ChatPage {
        try Endpoint<ChatPage>.chat(fifthChat, after: 0).decode(response(exchange))
    }

    static func every() throws -> ChatPage {
        try SailJSON.decode(ChatPage.self, from: Data(Goldens.bytes("chat/items.json")), route: "chat/items.json")
    }

    @Test func aLogIsReadItemByItemWithEveryField() throws {
        let page = try Self.page(try Exchange("chat-items"))
        let golden = try #require(try Goldens.object("http/chat-items.json")["response"] as? [String: Any])
        let session = try #require((golden["body"] as? [String: Any])?["items"] as? [[String: Any]]).dropFirst().first
        #expect(!page.ended)
        #expect(page.items.map(\.seq) == [1, 2, 3, 4, 5] && page.items.allSatisfy { $0.at.milliseconds == Goldens.pinnedMilliseconds })
        #expect(page.items.map(\.body) == [
            .message(.init(text: "hi", queued: false)),
            .session(.init(
                model: "claude-haiku-5-5", mode: "default", commands: try #require(session?["commands"] as? [String]),
                skills: try #require(session?["skills"] as? [String]), clipped: false
            )),
            .tool(.init(
                under: nil, id: "toolu_011VvCwXcvkemp321CMEyur6", kind: .known(.command), words: "Print probe-ok",
                detail: .command(.init(line: "echo probe-ok", background: false, clipped: false)), clipped: false
            )),
            .toolDone(.init(under: nil, id: "toolu_011VvCwXcvkemp321CMEyur6", output: "probe-ok", failed: false, clipped: false)),
            .turnEnded(.init(costUsd: 3.01485E-4, tokensIn: 23708, tokensOut: 86, durationMs: 940)),
        ])
    }

    /// A chat opened on a model says so first; its harness's list is read whole, each model by the
    /// name a choice is asked by, and the model chosen from it is asked of its process.
    @Test func aChatsModelsAndTheOneChosenAreReadFromItsLog() throws {
        let items = try Endpoint<ChatPage>.chat(modelChat, after: 0).decode(response(try Exchange("chat-items-model"))).items
        let chosen = try recordedModel()
        guard case let .models(listed)? = items.first(where: { if case .models = $0.body { true } else { false } })?.body else { Issue.record("no models are listed"); return }
        #expect(items.first?.body == .modelChanged(.init(model: chosen)))
        #expect(listed.models.count == 14 && listed.models.contains { $0.name == chosen && $0.label != chosen && $0.resolved != nil })
        #expect(listed.models.allSatisfy { !$0.name.isEmpty && $0.label?.isEmpty == false && !$0.clipped })
        guard case let .modelSet(set)? = items.last?.body else { Issue.record("the log ends with \(String(describing: items.last?.body))"); return }
        #expect(set.model == chosen && set.by == "dana" && set.request != nil)
    }

    @Test func whatAPersonAnsweredIsReadAsAnswered() throws {
        let items = try Endpoint<ChatPage>.chat(sixthChat, after: 0).decode(response(try Exchange("chat-items-answered"))).items
        func body(_ seq: Int64) -> ChatItem.Body? {
            items.first { $0.seq == seq }?.body
        }
        #expect(body(1) == .modeSet(.init(mode: "acceptEdits", request: nil, by: "dana")))
        guard case let .permission(always) = body(6) else { Issue.record("seq 6 is \(String(describing: body(6)))"); return }
        #expect(always.always.map(\.words.count) == [3] && always.always[0].words[0].hasPrefix("Allow this exact command: `touch always.txt`"))
        #expect(always.kind == .known(.command) && always.agent == nil && always.reason == nil && always.call == "toolu_01VH3wM1frxF9fXQX779TBXL")
        #expect(body(5) == .answered(.init(
            request: chatRequest(7), decision: .known(.deny), message: "use the existing spinner instead", answers: nil, by: "dana"
        )))
        #expect(body(7) == .answered(.init(request: chatRequest(9), decision: .known(.allowAlways), message: nil, answers: nil, by: "dana")))
        guard case let .question(question) = body(12) else { Issue.record("seq 12 is \(String(describing: body(12)))"); return }
        #expect(question.questions.map(\.multiSelect) == [true, false] && question.questions.map(\.header) == ["Colors", "Size"])
        #expect(question.questions[0].choices == ["Red", "Blue", "Green"].map { (label: String) in ChatItem.Choice(label: label, about: "Select \(label)", clipped: false) })
        #expect(body(13) == .answered(.init(
            request: chatRequest(12), decision: .known(.answer), message: nil,
            answers: [
                .init(question: "Which colors?", chosen: ["Red", "Blue"], own: nil),
                .init(question: "Which size?", chosen: [], own: "teal, but only on weekends"),
            ],
            by: "dana"
        )))
        #expect(body(14) == .plan(.init(
            id: chatRequest(13), call: "toolu_013gcyynq43U4qWvaJZkUQ9Q", plan: "Create /home/dev/workspace/hello.txt containing \"bye\".\n", clipped: false
        )))
        #expect(body(17) == .withdrawn(.init(id: chatRequest(14))) && body(18) == .interrupted)
        #expect(body(20) == .modeSet(.init(mode: "plan", request: chatRequest(15), by: "dana")))
    }

    @Test func everyGoldenLogDecodes() throws {
        let after = try Endpoint<ChatPage>.chat(fifthChat, after: 5).decode(response(try Exchange("chat-items-after")))
        #expect(after.items.map(\.body) == [
            .message(.init(text: "again", queued: false)), .message(.init(text: "and this", queued: true)),
            .turnEnded(.init(costUsd: 3.01485E-4, tokensIn: 23708, tokensOut: 86, durationMs: 940)), .delivered(.init(message: 7)),
        ])
        let ended = try Endpoint<ChatPage>.chat(fifthChat, after: 10).decode(response(try Exchange("chat-items-ended")))
        #expect(ended.ended && ended.items.isEmpty)
    }

    /// Every type the server logs is in the server's own golden of them, and reads as its case.
    @Test func everyTypeTheServerLogsIsACaseWithEveryField() throws {
        let items = try Self.every().items
        let types = try #require((try Goldens.object("chat/items.json")["items"] as? [[String: Any]])?.compactMap { $0["type"] as? String })
        #expect(Set(types) == Set(ChatItemType.allCases.map(\.rawValue)))
        #expect(!items.contains { if case .unknown = $0.body { true } else { false } })
        let bodies = items.map(\.body)
        #expect(bodies[2] == .told(.init(words: "Sail restarted, so the turn stopped.")))
        #expect(bodies[3] == .answered(.init(request: "req-1", decision: .known(.allowAlways), message: nil, answers: nil, by: "dana")))
        #expect(bodies[5] == .session(.init(model: nil, mode: "default", commands: ["compact"], skills: ["review"], clipped: false)))
        #expect(bodies[6] == .modeChanged(.init(mode: "acceptEdits", clipped: false)))
        #expect(bodies.suffix(3) == [
            .modelSet(.init(model: "swift", request: "req-2", by: "dana")),
            .models(.init(models: [.init(name: "swift", label: "Swift 2", about: "Fastest for quick answers", resolved: "swift-2"), .init(name: "deep", label: "deep")])),
            .modelChanged(.init(model: "swift")),
        ])
        #expect(bodies[7] == .text(.init(under: nil, text: "Reading the file.", newParagraph: true, clipped: false)))
        #expect(bodies[8] == .text(.init(under: "toolu_sub", text: " and the next.", newParagraph: false, clipped: false)))
        #expect(bodies[15] == .toolDone(.init(under: nil, id: "toolu_cmd", output: "BUILD SUCCESSFUL", failed: false, clipped: false)))
        #expect(bodies[16] == .permission(.init(
            id: "req-2", call: "toolu_cmd", agent: "agent-1", kind: .known(.command), words: "Run the tests", reason: "It runs a command.",
            detail: .command(.init(line: "./gradlew test", background: true, clipped: false)),
            always: [.init(words: ["Allow ./gradlew test from now on."])], clipped: false
        )))
        #expect(bodies[17] == .question(.init(id: "req-3", call: "toolu_ask", questions: [.init(
            question: "Which size?", header: nil,
            choices: [.init(label: "Small", about: "The small one", clipped: false), .init(label: "Large", about: nil, clipped: false)],
            multiSelect: false, clipped: false
        )])))
        #expect(bodies[20] == .retrying(.init(attempt: 1, attempts: 10, delayMs: 500, error: "Overloaded", clipped: false)))
        #expect(bodies[21] == .compacted(.init(trigger: "auto", tokensBefore: 120_000, tokensAfter: 30_000, clipped: false)))
        #expect(bodies[22] == .interrupted && bodies[25] == .selfStarted)
        #expect(bodies[23] == .refused(.init(id: nil, words: "That mode is not one this chat has.", clipped: false)))
        #expect(bodies[24] == .unreadable(.init(tooLarge: true, stopped: false)))
        let failures = bodies.compactMap { body -> ChatItem.Failed? in if case let .failed(failed) = body { failed } else { nil } }
        #expect(failures.map(\.login) == [.refused, .limited(resets: "15:00 UTC"), .undelivered, nil])
        #expect(bodies[30] == .turnEnded(.init(costUsd: nil, tokensIn: 100, tokensOut: 20, durationMs: 900)))
    }

    /// Each tool row whole, its detail read by its own type and the subagent it is under.
    @Test func everyToolIsReadWithItsDetailByItsOwnTypeAndWhatItIsUnder() throws {
        let tools = try Self.every().items.compactMap { item -> ChatItem.Tool? in if case let .tool(tool) = item.body { tool } else { nil } }
        #expect(tools == [
            .init(
                under: nil, id: "toolu_cmd", kind: .known(.command), words: "Run the tests",
                detail: .command(.init(line: "./gradlew test", background: true, clipped: false)), clipped: false
            ),
            .init(
                under: "toolu_sub", id: "toolu_edit", kind: .known(.edit), words: "Edit four files",
                detail: .edit([
                    .init(kind: .known(.change), path: "a.txt", from: nil, before: "old", after: "new", everywhere: true, clipped: false),
                    .init(kind: .known(.add), path: "b.txt", from: nil, before: nil, after: "made", everywhere: false, clipped: false),
                    .init(kind: .known(.delete), path: "c.txt", from: nil, before: "gone", after: nil, everywhere: false, clipped: false),
                    .init(kind: .known(.move), path: "e.txt", from: "d.txt", before: "x", after: "y", everywhere: false, clipped: false),
                ]),
                clipped: false
            ),
            .init(under: nil, id: "toolu_read", kind: .known(.read), words: "Read the README", detail: .read(.init(path: "README.md", clipped: false)), clipped: false),
            .init(
                under: nil, id: "toolu_find", kind: .known(.search), words: "Find the TODOs",
                detail: .search(.init(what: "TODO", where: "src", clipped: false)), clipped: false
            ),
            .init(
                under: nil, id: "toolu_web", kind: .known(.web), words: "Fetch the docs",
                detail: .fetch(.init(address: "https://example.com/docs", clipped: false)), clipped: false
            ),
            .init(
                under: nil, id: "toolu_mcp", kind: .known(.mcp), words: "Ask the tracker",
                detail: .other(.init(name: "tracker_lookup", input: #"{"id":7}"#, clipped: false)), clipped: false
            ),
        ])
    }

    @Test func aTypeThisAppDoesNotKnowIsKeptWithItsSeqAndThePageReads() throws {
        let page = try Self.page(try Exchange("chat-items").altered(at: ["items", 2, "type"], to: "drydock"))
        try #require(page.items.count == 5)
        #expect(page.items[2].seq == 3 && page.items[2].at.milliseconds == Goldens.pinnedMilliseconds)
        #expect(page.items[2].body == .unknown("drydock"))
        let detail = try Self.page(try Exchange("chat-items").altered(at: ["items", 2, "detail", "type"], to: "telescope"))
        guard case let .tool(tool) = detail.items[2].body else { Issue.record("not a tool"); return }
        #expect(tool.detail == .unknown("telescope"))
        let kind = try Self.page(try Exchange("chat-items").altered(at: ["items", 2, "kind"], to: "lighthouse"))
        guard case let .tool(lit) = kind.items[2].body else { Issue.record("not a tool"); return }
        #expect(lit.kind == .unknown("lighthouse"))
    }

    /// A body that does not read is kept in its place, its reason naming its seq, and the items
    /// around it read: a row the server kept as an older server wrote it never blanks a chat. An
    /// entry without its seq, instant or type cannot be placed, so the page fails.
    @Test func aKnownTypeMissingAFieldIsKeptUndecodableNamingItsSeqAndThePageReads() throws {
        let missing = try Self.page(try Exchange("chat-items").altered(at: ["items", 2, "id"], to: nil))
        try #require(missing.items.map(\.seq) == [1, 2, 3, 4, 5])
        #expect(missing.items[2].at.milliseconds == Goldens.pinnedMilliseconds)
        #expect(missing.items[2].body == .undecodable(type: .tool, reason: "id: it is missing, in the item at seq 3"))
        #expect(missing.items[3].body == (try Self.page(try Exchange("chat-items"))).items[3].body)
        let nested = try Self.page(try Exchange("chat-items").altered(at: ["items", 2, "detail", "background"], to: nil))
        try #require(nested.items.count == 5)
        #expect(nested.items[2].body == .undecodable(type: .tool, reason: "detail.background: it is missing, in the item at seq 3"))
        let null = try Self.page(try Exchange("chat-items").altered(at: ["items", 4, "tokens_in"], to: NSNull()))
        try #require(null.items.count == 5)
        #expect(null.items[4].body == .undecodable(type: .turnEnded, reason: "tokens_in: it is null, in the item at seq 5"))
        let route = "GET /v1/sessions/\(fifthChat)/chat?after=0"
        for field in ["seq", "at", "type"] {
            #expect(throws: SailError.undecodable(Undecodable(route: route, field: "items[0].\(field)", reason: "it is missing"))) {
                try Self.page(try Exchange("chat-items").altered(at: ["items", 0, field], to: nil))
            }
        }
    }

    /// A text kept from before the server wrote `clipped` reads as one undecodable row, and the
    /// message before it as itself.
    @Test func aTextOfAnOlderShapeIsKeptAndThePageReads() throws {
        let items = try #require(try Goldens.object("chat/items.json")["items"] as? [[String: Any]])
        var text = try #require(items.first { $0["type"] as? String == "text" })
        text["seq"] = 2
        text.removeValue(forKey: "clipped")
        let page = try Self.page(try Exchange("chat-items").altered(at: ["items", 1], to: text))
        try #require(page.items.map(\.seq) == [1, 2, 3, 4, 5])
        #expect(page.items[0].body == .message(.init(text: "hi", queued: false)))
        #expect(page.items[1].body == .undecodable(type: .text, reason: "clipped: it is missing, in the item at seq 2"))
    }

    /// A request whose body does not read is kept, and the conversation after it reads: its answer,
    /// the next request, the turn's end.
    @Test func aPermissionWithABadFieldIsKeptAndTheConversationContinues() throws {
        let bad = try Exchange("chat-items-answered").altered(at: ["items", 5, "id"], to: NSNull())
        let items = try Endpoint<ChatPage>.chat(sixthChat, after: 0).decode(response(bad)).items
        let golden = try Endpoint<ChatPage>.chat(sixthChat, after: 0).decode(response(try Exchange("chat-items-answered"))).items
        try #require(items.count == golden.count)
        #expect(items[5].seq == 6)
        #expect(items[5].body == .undecodable(type: .permission, reason: "id: it is null, in the item at seq 6"))
        #expect(Array(items.dropFirst(6)) == Array(golden.dropFirst(6)) && Array(items.prefix(5)) == Array(golden.prefix(5)))
    }

    /// The end of an Antigravity edit as the server logged it: agy gave back only the diff, so the
    /// server left the output out, and the call reads as done with none.
    @Test func aCallThatGaveBackNoTextReadsAsDoneWithoutOutput() throws {
        let logged: [String: Any] = [
            "seq": 10, "at": "2026-11-11T09:00:00.656Z", "type": "tool_done", "id": "call_17754462691461843919", "failed": false, "clipped": false,
        ]
        let page = try Self.page(try Exchange("chat-items").altered(at: ["items"], to: [logged]))
        #expect(page.items.map(\.body) == [.toolDone(.init(under: nil, id: "call_17754462691461843919", output: nil, failed: false, clipped: false))])
    }

    /// Each field the server leaves out where the harness said none reads as absent, never as an
    /// item that does not read: a call's output and words, a request's words and the call it is
    /// about, a refusal's and a failure's words, a model's label, an other call's tool.
    @Test func aFieldTheHarnessMayNotSayReadsAsAbsent() throws {
        let written = Exchange(method: "GET", path: "/", status: 200, body: Data(try Goldens.bytes("chat/items.json")))
        let unsaid: [[any JSONPathStep]] = [
            [15, "output"], [9, "words"], [16, "words"], [16, "call"], [23, "words"], [26, "words"], [33, "models", 0, "label"], [14, "detail", "name"],
        ]
        let whole = try Self.page(written).items
        for path in unsaid {
            let read = try Self.page(try written.altered(at: ["items"] + path, to: nil)).items
            let index = try #require(path.first as? Int)
            if case .undecodable = read[index].body { Issue.record("\(path) left out does not read: \(read[index].body)") }
            #expect(read[index].body != whole[index].body, "\(path) was not left out")
        }
    }

    /// A number that does not fit its field, written as raw JSON, is kept as the item that does not
    /// read, its reason naming only the seq, never the number; the items around it read as written.
    @Test(arguments: ["1.5", "1e30", "123456789012345678901234567890"])
    func aNumberThatDoesNotFitIsKeptAndThePageReads(_ number: String) throws {
        let golden = try Exchange("chat-items-answered")
        let marked = try golden.altered(at: ["items", 18, "tokens_in"], to: "tokens-in-of-seq-19")
        let raw = try #require(String(data: marked.body, encoding: .utf8)).replacingOccurrences(of: "\"tokens-in-of-seq-19\"", with: number)
        let bad = Exchange(method: golden.method, path: golden.path, status: golden.status, body: Data(raw.utf8))
        let items = try Endpoint<ChatPage>.chat(sixthChat, after: 0).decode(response(bad)).items
        let read = try Endpoint<ChatPage>.chat(sixthChat, after: 0).decode(response(golden)).items
        try #require(items.count == read.count)
        #expect(items[18].seq == 19)
        #expect(items[18].body == .undecodable(type: .turnEnded, reason: "it does not read, in the item at seq 19"))
        #expect(Array(items.prefix(18)) == Array(read.prefix(18)) && Array(items.dropFirst(19)) == Array(read.dropFirst(19)))
    }

    /// CI stays as strict as a failed page was: no item the server wrote reads as undecodable or
    /// as a type this app does not know.
    @Test func noGoldenItemIsUndecodableOrUnknown() throws {
        var pages = [try Self.every()]
        for name in try Goldens.names(in: "http").filter({ $0.hasPrefix("chat-items") }) {
            pages.append(try Endpoint<ChatPage>.chat(fifthChat, after: 0).decode(response(try Exchange(name))))
        }
        #expect(pages.count > 4)
        for item in pages.flatMap(\.items) {
            switch item.body {
            case .undecodable, .unknown: Issue.record("the item at seq \(item.seq) reads as \(item.body)")
            default: continue
            }
        }
    }

    @Test func anEndedSignInMidChatIsTheEndedSignInAndToldOnce() async throws {
        let told = Told()
        let unsigned = Exchange(method: "GET", path: "/v1/sessions/\(fifthChat)/chat?after=0", status: 401, body: try Exchange("refusal-missing-bearer-token").body)
        let client = SailClient(transport: RecordedServer([unsigned]), token: "tok") { told.tell() }
        await #expect(throws: SailError.signIn(.ended)) { try await client.send(.chat(fifthChat, after: 0)) }
        #expect(told.count == 1)
    }

    @Test func aWithdrawnRequestIsRefusedInTheServersWords() async throws {
        let (result, _) = try await answer("refusal-chat-request-withdrawn") { client in
            try await client.send(.answer(chatRequest(14), chat: sixthChat, with: .allow))
        }
        #expect(throws: SailError.refused(Refusal(
            code: .known(.requestWithdrawn), message: "Claude Code no longer waits for this answer, so it was not sent.",
            action: "Answer what it asks next, or send a message."
        ))) { try result.get() }
    }

    @Test func eachRouteReadsItsAnswerAsTheServerWroteIt() throws {
        func read<Response>(_ endpoint: Endpoint<Response>, _ name: String) throws -> Response {
            try endpoint.decode(response(try Exchange(name)))
        }
        #expect(try read(.openChat(claudeChat, workspace: "berth", project: "harbor"), "chat-opened") == ChatOpened(session: fifthChat))
        #expect(try read(.send("hi", chat: fifthChat), "chat-message-sent") == ChatSent(seq: 1, queued: false))
        #expect(try read(.send("and this", chat: fifthChat), "chat-message-queued") == ChatSent(seq: 7, queued: true))
        #expect(try read(.answer(chatRequest(9), chat: sixthChat, with: .allowAlways), "chat-request-allowed-always") == ChatLogged(seq: 7))
        #expect(try read(.setMode("plan", chat: sixthChat), "chat-mode-set") == ChatLogged(seq: 20))
        #expect(try read(.setModel(try recordedModel(), chat: modelChat), "chat-model-set") == ChatLogged(seq: 6))
        #expect(try read(.interrupt(chat: sixthChat), "chat-stopping") == ChatStopping(stopping: true))
        #expect(try read(.interrupt(chat: sixthChat), "chat-not-stopping") == ChatStopping(stopping: false))
        #expect(try read(.endChat(fifthChat), "chat-ended") == NoContent())
    }

    @Test func eachDecisionIsSentByItsOwnName() throws {
        #expect(ChatAnswer.allow.decision.rawValue == "allow" && ChatAnswer.allowAlways.decision.rawValue == "allow_always")
        #expect(ChatAnswer.deny(nil).decision == .deny && ChatAnswer.answer([:]).decision == .answer)
        let denied = try #require(try Endpoint<ChatLogged>.answer(chatRequest(7), chat: sixthChat, with: .deny(nil)).request.body)
        #expect(String(decoding: denied, as: UTF8.self) == #"{"decision":"deny"}"#)
    }

    /// The agents route names the forms each harness opens in and how a chat of it starts.
    @Test func everyOfferSaysItsFormsAndHowItChats() throws {
        for name in try Goldens.names(in: "http").filter({ $0.hasPrefix("workspace-agents") }) {
            let agents = try Endpoint.agents(workspace: "any", project: "harbor").decode(response(try Exchange(name)))
            for offer in agents.offered {
                #expect(!offer.forms.isEmpty, "\(name): \(offer.harness) opens in no form")
                #expect(offer.forms.contains(.known(.chat)) == (offer.chat != nil), "\(name): \(offer.harness)")
            }
        }
        let agents = try Endpoint.agents(workspace: "berth", project: "harbor").decode(response(try Exchange("workspace-agents")))
        #expect(agents.offered.map(\.forms) == [[.known(.terminal), .known(.chat)], [.known(.terminal), .known(.chat)], [.known(.terminal), .known(.chat)]])
        let chat = try #require(agents.offered.first?.chat)
        #expect(chat.modes.map(\.label) == ["Asks first", "Edits freely", "Plans first"] && chat.modeDefault == "default" && chat.inside)
    }

    @Test func thePreferenceIsReadAndKeptByItsWord() throws {
        #expect(try Endpoint.preferences.decode(response(try Exchange("preferences"))) == Preferences(sessionForm: .known(.chat)))
        let kept = try Endpoint.setPreferences(Preferences(sessionForm: .known(.both)))
        #expect(try kept.decode(response(try Exchange("preferences-set"))) == Preferences(sessionForm: .known(.both)))
        let later = try Exchange("preferences").altered(at: ["session_form"], to: "pair")
        #expect(try Endpoint.preferences.decode(response(later)).sessionForm == .unknown("pair"))
    }
}

/// How many times a client was told its sign-in ended.
final class Told: Sendable {
    private let told = Mutex(0)

    func tell() {
        told.withLock { $0 += 1 }
    }

    var count: Int {
        told.withLock { $0 }
    }
}
