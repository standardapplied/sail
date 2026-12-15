import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The items a golden's page holds, read as the client reads the server's JSON.
func page(_ golden: String) throws -> ChatPage {
    try SailJSON.decode(ChatPage.self, from: Exchange(golden).body, route: golden)
}

/// The server's own item of every type, in `chat/items.json`, as one page.
func written() throws -> ChatPage {
    try SailJSON.decode(ChatPage.self, from: Data(Goldens.bytes("chat/items.json")), route: "chat/items.json")
}

/// The server's own item of `type`, in `chat/items.json`, with `fields` in place of its own.
func written(_ type: String, _ fields: [String: Any]) throws -> ChatItem {
    let items = try Goldens.object("chat/items.json")["items"] as? [[String: Any]] ?? []
    let own = try #require(items.first { $0["type"] as? String == type }, "the server writes no \(type)")
    return try SailJSON.decode(ChatItem.self, from: JSONSerialization.data(withJSONObject: own.merging(fields) { $1 }), route: type)
}

/// The body of the item numbered `seq` on `page`.
func body(_ page: ChatPage, _ seq: Int64) throws -> ChatItem.Body {
    try #require(page.items.first { $0.seq == seq }, "no item \(seq)").body
}
