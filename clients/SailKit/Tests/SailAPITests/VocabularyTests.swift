import SailAPI
import SailKitTestSupport
import Testing

@Suite struct VocabularyTests {
    @Test func eachEnumHoldsTheWordsTheServersOwnEnumDoesInItsOrder() throws {
        #expect(ErrorCode.allCases.map(\.rawValue) == (try Goldens.vocabulary("error_codes")))
        #expect(Role.allCases.map(\.rawValue) == (try Goldens.vocabulary("roles")))
        #expect(Runner.allCases.map(\.rawValue) == (try Goldens.vocabulary("remedy_runners")))
    }

    /// A chat's words: an item, a detail, a tool kind, a change kind or a decision the server adds
    /// turns this red until the app reads it.
    @Test func eachChatEnumHoldsTheWordsOfTheServersChatInItsOrder() throws {
        #expect(ChatItemType.allCases.map(\.rawValue) == (try Goldens.vocabulary("chat_item_types")))
        #expect(ChatDetailType.allCases.map(\.rawValue) == (try Goldens.vocabulary("chat_detail_types")))
        #expect(ChatToolKind.allCases.map(\.rawValue) == (try Goldens.vocabulary("chat_tool_kinds")))
        #expect(ChatChangeKind.allCases.map(\.rawValue) == (try Goldens.vocabulary("chat_change_kinds")))
        #expect(ChatDecision.allCases.map(\.rawValue) == (try Goldens.vocabulary("chat_decisions")))
    }

    @Test func aKnownWordReadsAsItsCaseAndAnyOtherAsItself() {
        #expect(Open<ErrorCode>(rawValue: "invalid_bearer_token") == .known(.invalidBearerToken))
        #expect(Open<ErrorCode>(rawValue: "drydock") == .unknown("drydock"))
        #expect(Open(ErrorCode.invalidBearerToken).rawValue == "invalid_bearer_token")
        #expect(Open<ErrorCode>.unknown("drydock").rawValue == "drydock")
    }
}
