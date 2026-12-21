import Foundation
import SailAPI
import Testing
@testable import SailPhoneSession

@MainActor
struct ThreadsDemoTests {
    private func server() -> DemoServer {
        DemoServer(goldens: Support.goldens)
    }

    private func get(_ path: String) async throws -> [String: Any] {
        let answer = try await server().send(HTTPRequest(method: .get, path: path))
        #expect(answer.status == 200)
        return try #require(JSONSerialization.jsonObject(with: answer.body) as? [String: Any])
    }

    @Test func theLaunchNamesAThreadAndANewThread() {
        #expect(PhoneLaunch(arguments: ["-fake", "-place", "thread:abc"]).place == .destination(.thread("abc")))
        #expect(PhoneLaunch(arguments: ["-place", "newthread"]).place == .newThread(inChannelNamed: nil))
        #expect(PhoneLaunch(arguments: ["-place", "newthread:infra"]).place == .newThread(inChannelNamed: "infra"))
        #expect(PhoneLaunch(arguments: ["-place", "channel:infra"]).place == .channel(named: "infra"))
    }

    @Test func theFirstChannelHoldsSixtyThreadsInTwoPages() async throws {
        let first = try await get("/v1/channels/\(DemoCompany.recordedChannel)/threads?limit=50")
        let threads = try #require(first["threads"] as? [[String: Any]])
        #expect(threads.count == 50 && first["next"] as? String == "50")
        let second = try await get("/v1/channels/\(DemoCompany.recordedChannel)/threads?limit=50&before=50")
        let inboxHere = DemoInbox.threads.filter { $0.channel == 0 }.count
        #expect((second["threads"] as? [[String: Any]])?.count == 10 + inboxHere && second["next"] == nil)
    }

    @Test func eachOtherChannelHoldsItsOwnThreadsAndOneNone() async throws {
        let infra = try await get("/v1/channels/\(DemoCompany.id(0))/threads?limit=50")
        #expect((infra["threads"] as? [[String: Any]])?.prefix(3).map { $0["title"] as? String } == ["Disk alerts on node 4", "Rotate the API keys", "Backups"])
        let support = try await get("/v1/channels/\(DemoCompany.id(3))/threads?limit=50")
        #expect((support["threads"] as? [[String: Any]])?.isEmpty == true)
    }

    @Test func aThreadWithSubThreadsHasThemAndTheirParent() async throws {
        let thread = try await get("/v1/threads/\(DemoThreads.Known.shipHeader)")
        #expect(thread["children_count"] as? Int == 2 && thread["children_running"] as? Int == 1)
        #expect((thread["queue"] as? [[String: Any]])?.first?["agent"] as? String == "codex")
        let children = try await get("/v1/threads/\(DemoThreads.Known.shipHeader)/children")
        let rows = try #require(children["threads"] as? [[String: Any]])
        #expect(rows.compactMap { $0["title"] as? String }.sorted() == ["Drive steps", "Update the design spec"])
        #expect(rows.allSatisfy { $0["parent_thread_id"] as? String == DemoThreads.Known.shipHeader })
    }

    @Test func theReleaseThreadAsksThePersonToApprove() async throws {
        let messages = try await get("/v1/threads/\(DemoThreads.Known.release)/messages?limit=50")
        let kinds = (messages["messages"] as? [[String: Any]])?.compactMap { $0["kind"] as? String }
        #expect(kinds?.contains("ask") == true)
        let thread = try await get("/v1/threads/\(DemoThreads.Known.release)")
        #expect((thread["ask"] as? [String: Any])?["to"] as? String == DemoThreads.me)
    }

    @Test func aChannelsMembersIncludeTwoAgents() async throws {
        let members = try await get("/v1/channels/\(DemoCompany.recordedChannel)/members")
        let kinds = (members["members"] as? [[String: Any]])?.compactMap { $0["kind"] as? String }
        #expect(kinds?.filter { $0 == "agent" }.count == 2)
    }

    @Test func aRouteTheseDoNotNameIsStillAnsweredByTheGoldens() async throws {
        let answer = try await server().send(HTTPRequest(method: .get, path: "/v1/me"))
        #expect(answer.status == 200)
    }
}

@MainActor
struct InboxThreadsDemoTests {
    private func get(_ server: DemoServer, _ path: String) async throws -> [String: Any] {
        let answer = try await server.send(HTTPRequest(method: .get, path: path))
        #expect(answer.status == 200, "\(path)")
        return try #require(JSONSerialization.jsonObject(with: answer.body) as? [String: Any])
    }

    @Test func everyInboxRowOpensAThreadThatSaysWhatTheRowSays() async throws {
        let server = DemoServer(goldens: Support.goldens)
        for list in ["/v1/inbox", "/v1/inbox?state=done"] {
            let items = try #require(try await get(server, list)["items"] as? [[String: Any]])
            #expect(!items.isEmpty)
            for item in items {
                let id = try #require(item["thread_id"] as? String)
                let thread = try await get(server, "/v1/threads/\(id)")
                #expect(thread["title"] as? String == item["thread_title"] as? String)
                let messages = try #require(try await get(server, "/v1/threads/\(id)/messages?limit=50")["messages"] as? [[String: Any]])
                #expect(messages.contains { ($0["text"] as? String) == item["text"] as? String || ($0["ask"] as? [String: Any])?["question"] as? String == item["text"] as? String })
                if let message = item["message"] as? String, item["state"] as? String != "done" {
                    // An ask the item carries is open in its thread, asked of the person.
                    #expect((thread["ask"] as? [String: Any])?["message"] as? String == message)
                }
            }
        }
    }

    @Test func anAnswerFromTheCardOrTheRowSettlesTheAskInItsThread() async throws {
        let server = DemoServer(goldens: Support.goldens)
        let items = try #require(try await get(server, "/v1/inbox")["items"] as? [[String: Any]])
        let approval = try #require(items.first { $0["kind"] as? String == "approval" })
        let thread = try #require(approval["thread_id"] as? String), message = try #require(approval["message"] as? String)
        let body = try JSONSerialization.data(withJSONObject: ["client_id": "ans-1", "decision": "allow"])
        let answer = try await server.send(HTTPRequest(method: .post, path: "/v1/threads/\(thread)/messages/\(message):answer", body: body))
        #expect(answer.status == 201)
        let reply = try #require(JSONSerialization.jsonObject(with: answer.body) as? [String: Any])
        #expect(reply["kind"] as? String == "answer" && reply["client_id"] as? String == "ans-1")
        #expect(try await get(server, "/v1/threads/\(thread)")["ask"] == nil)
        let messages = try #require(try await get(server, "/v1/threads/\(thread)/messages?limit=50")["messages"] as? [[String: Any]])
        #expect(messages.contains { $0["kind"] as? String == "answer" })
    }

    @Test func theLongThreadHoldsAsManyLinesAsAsked() async throws {
        let server = DemoServer(goldens: Support.goldens, chatLines: 5_000)
        let messages = try #require(try await get(server, "/v1/threads/\(DemoThreads.long)/messages?limit=50")["messages"] as? [[String: Any]])
        #expect(messages.count == 5_000)
        let none = DemoServer(goldens: Support.goldens)
        await #expect(throws: SailError.self) { try await none.send(HTTPRequest(method: .get, path: "/v1/threads/\(DemoThreads.long)")) }
    }

    @Test func theLaunchAsksForALongThreadAndStreamedWords() {
        let launch = PhoneLaunch(arguments: ["-fake", "-chat-lines", "5000", "-fake-stream"])
        #expect(launch.chatLines == 5_000 && launch.streamsWords)
    }
}
