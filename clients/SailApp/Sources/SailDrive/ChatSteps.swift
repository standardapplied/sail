import Foundation
import SailAPI
import SailKitTestSupport

/// The drive's chat server: a ``ChatDesk`` holding every chat the run opens, answering the chat
/// routes of the goldens' control plane and its reads; a chat step logs items into it.
final class DriveChats: Transport, Sendable {
    let desk: ChatDesk

    init() {
        desk = (try? ChatDesk(now: { Date() })) ?? DriveChats.unreadable()
    }

    private static func unreadable() -> ChatDesk {
        fatalError("the drive's ChatDesk cannot read its goldens")
    }

    /// Whether `request` is a chat's: opening one in a workspace, or a call or read of one.
    func serves(_ request: HTTPRequest) -> Bool {
        let path = request.path.split(separator: "?").first.map(String.init) ?? ""
        return path.hasPrefix("/v1/sessions/") || (request.method == .post && path.hasSuffix("/chats"))
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        try await desk.send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await desk.open(request)
    }
}

/// A chat item a step logs: its type and its fields, in place of the server's own; a call's
/// detail, whole and unclipped, in place of the server's command.
struct ChatAppend: Decodable {
    var type: String
    var fields: [String: String]?
    var detail: [String: String]?

    var logged: [String: any Sendable] {
        var logged = (fields ?? [:]).mapValues { $0 as any Sendable }
        if let detail { logged["detail"] = detail.reduce(into: ["clipped": false] as [String: any Sendable]) { $0[$1.key] = $1.value } }
        return logged
    }
}

extension Driver {
    /// The chat steps, on the drive's chat server and the chat in front.
    func performChat(_ step: Step) async -> (Bool, String)? {
        let desk = GoldenDesk.chats.desk
        let newest = desk.chats.last ?? ""
        if let item = step.chatAppend {
            do {
                let seq = try desk.append(item.type, to: newest, item.logged)
                return (true, "logged \(item.type) at \(seq) in \(newest)")
            } catch {
                return (false, "the chat server logged no \(item.type): \(error)")
            }
        }
        if let count = step.chatMany {
            for index in 1 ... max(count, 1) {
                _ = try? desk.append("message", to: newest, ["text": "Message \(index) of a long conversation about the berths at pier 4."])
            }
            return (true, "logged \(count) messages in \(newest)")
        }
        if let open = step.chatTurn {
            desk.turnOpen(newest, open)
            return (true, "a turn \(open ? "open" : "closed") in \(newest)")
        }
        if step.chatEnd == true {
            desk.end(newest)
            return (true, "ended \(newest)")
        }
        if step.chatRestart == true {
            desk.restart()
            return (true, "the chat server restarted")
        }
        if step.chatBoundPasses == true {
            desk.boundPasses()
            return (true, "every held read answered empty")
        }
        if step.chatSignOut == true {
            desk.signOut()
            return (true, "the chat server ended the sign-in")
        }
        if let words = step.chatSays {
            let unsaid = step.chatSaysNot ?? []
            let said = await waitUntil(step.seconds ?? 10) {
                let shown = self.shell.thisMac.chatWords
                return words.allSatisfy { word in shown.contains { $0.contains(word) } } && !unsaid.contains { word in shown.contains { $0.contains(word) } }
            }
            return (said, said ? "says \(words), none of \(unsaid)" : "says \(shell.thisMac.chatWords), not \(words) without \(unsaid)")
        }
        if step.chatScrollTop == true {
            return shell.thisMac.scrollChatToTop() ? (true, "scrolled to the top") : (false, "no chat in front")
        }
        if step.chatDeliver == true {
            let seqs = desk.queued(in: newest)
            for seq in seqs {
                _ = try? desk.append("delivered", to: newest, ["message": seq])
            }
            return (!seqs.isEmpty, "delivered \(seqs) in \(newest)")
        }
        if let front = step.chatInFront {
            let reached = await waitUntil(step.seconds ?? 10) { self.shell.thisMac.chatWords.isEmpty != front }
            return (reached, "a chat is \(shell.thisMac.chatWords.isEmpty ? "not " : "")in front")
        }
        if let marks = step.tabMarks {
            let model = { self.shell.thisMac.model }
            let shown = { Set(model().tabs.map { "\(model().mark(of: $0.id))" }) }
            let all = await waitUntil(step.seconds ?? 10) { Set(marks).isSubset(of: shown()) }
            return (all, "the strip marks \(shown().sorted()), \(marks) wanted")
        }
        if let most = step.newTabsUntilAFadeDot {
            let strip = shell.thisMac.strip
            for _ in 0 ..< most where !strip.dotsOnTheFades.before {
                shell.thisMac.newTab(nil)
                strip.layoutSubtreeIfNeeded()
            }
            let shown = await waitUntil(step.seconds ?? 5) { strip.dotsOnTheFades.before }
            return (shown, shown ? "a dot on the leading fade" : "no dot on the leading fade after \(most) new tabs")
        }
        if let count = step.chatEnds {
            let ended = await waitUntil(step.seconds ?? 10) { desk.requests.filter { $0.path.hasSuffix(":end") }.count == count }
            return (ended, "\(desk.requests.filter { $0.path.hasSuffix(":end") }.count) ended, \(count) wanted")
        }
        return nil
    }
}
