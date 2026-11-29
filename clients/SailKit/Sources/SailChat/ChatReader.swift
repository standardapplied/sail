import SailAPI
import Synchronization

/// What a chat's reader hands on: a page of items, why a read failed (it asks again), or that the
/// chat is not the person's to read (it stops).
public enum ChatRead: Equatable, Sendable {
    case page(ChatPage)
    case trouble(SailError)
    case gone(Refusal)
}

/// Follows one chat's log by long-poll, from the last seq it took, handing on every answer. An
/// empty answer asks again at once; a failure asks again after 1, 2, 4 … 30 s, back to 1 s after
/// the next answer. It stops for
/// good once a page says the chat ended, on not found (said once), on an ended sign-in (told once,
/// by the client), and when cancelled. It only reads.
public struct ChatReader: Sendable {
    public static let first: Duration = .seconds(1)
    public static let longest: Duration = .seconds(30)

    private let chat: String
    private let client: SailClient
    private let pause: @Sendable (Duration) async throws -> Void

    public init(_ chat: String, on client: SailClient, pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.chat = chat
        self.client = client
        self.pause = pause
    }

    /// Reads the chat's items after `seq`, handing each read to `hand`, until it stops.
    public func read(after seq: Int64, _ hand: (ChatRead) async -> Void) async {
        var after = seq, wait = Self.first
        while !Task.isCancelled {
            do throws(SailError) {
                let page = try await client.send(.chat(chat, after: after))
                wait = Self.first
                after = max(after, page.items.last?.seq ?? after)
                guard !Task.isCancelled else { return }
                await hand(.page(page))
                if page.ended { return }
            } catch .signIn {
                return
            } catch let .refused(refusal) where refusal.code == .known(.notFound) {
                await hand(.gone(refusal))
                return
            } catch {
                guard !Task.isCancelled else { return }
                await hand(.trouble(error))
                do { try await pause(wait) } catch { return }
                wait = min(wait * 2, Self.longest)
            }
        }
    }
}

/// Every chat's one reader, as the person signed in now: following a chat again cancels its
/// earlier reader, a reader ends with the stream its view awaits (the tab closed), and a change of
/// who is signed in cancels them all, since a reader never outlives the sign-in it was made under.
public final class ChatReaders: Sendable {
    private struct Reading {
        let id: Int
        let task: Task<Void, Never>
    }

    private struct State {
        var client: SailClient?
        var reading: [String: Reading] = [:]
        var made = 0
    }

    private let state = Mutex(State())
    private let pause: @Sendable (Duration) async throws -> Void

    public init(pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.pause = pause
    }

    /// The chats a reader follows now.
    var following: Set<String> {
        state.withLock { Set($0.reading.keys) }
    }

    /// Reads as `client` from now on, or as no one: every reader made before is cancelled.
    public func signedIn(_ client: SailClient?) {
        let cancelled = state.withLock { state in
            defer { (state.client, state.reading) = (client, [:]) }
            return state.reading.values.map(\.task)
        }
        cancelled.forEach { $0.cancel() }
    }

    /// Chat `chat`'s reads after `seq`, by its one reader; finished at once while no one is signed in.
    public func follow(_ chat: String, after seq: Int64) -> AsyncStream<ChatRead> {
        let (reads, into) = AsyncStream.makeStream(of: ChatRead.self)
        let earlier = state.withLock { state -> Task<Void, Never>? in
            let earlier = state.reading.removeValue(forKey: chat)?.task
            guard let client = state.client else {
                into.finish()
                return earlier
            }
            state.made += 1
            let id = state.made, reader = ChatReader(chat, on: client, pause: pause)
            let task = Task {
                await reader.read(after: seq) { into.yield($0) }
                into.finish()
            }
            state.reading[chat] = Reading(id: id, task: task)
            into.onTermination = { [weak self] _ in
                task.cancel()
                self?.forget(chat, id)
            }
            return earlier
        }
        earlier?.cancel()
        return reads
    }

    /// Stops chat `chat`'s reader.
    public func stop(_ chat: String) {
        state.withLock { $0.reading.removeValue(forKey: chat) }?.task.cancel()
    }

    private func forget(_ chat: String, _ id: Int) {
        state.withLock { state in
            if state.reading[chat]?.id == id { state.reading[chat] = nil }
        }
    }
}
