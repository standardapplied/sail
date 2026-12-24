import Foundation
import SailAPI
import SailChat

/// The person's rename of a thread (`PATCH /v1/threads/{t}`, WIRE.md 4zi), from the title in its header, kept until the server
/// answers it, or, failed, until it is sent again or its sheet lets it go; a failure that lands while no sheet shows its thread is let
/// go as it lands. One that failed in words made nothing (``SailError/tookNothing``); any other failure may follow a rename the server
/// did (`mayBeTaken`). Sent again, the last one wins, so a rename is never sent again by itself. Taken, it is let go: the thread its
/// answer places holds the title, as the rename's own `thread.changed` says to everyone.
public struct ThreadRename: Equatable, Sendable {
    public let thread: String
    /// The title asked for; nil, untitled.
    public let title: String?
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
}

extension SessionStore {
    /// Whether a rename of `thread` is offered by what the store holds: the thread is held and is no company agent's desk, which its
    /// agent's name titles (the server refuses it, `409`). Whether the person is its owner, its channel's creator or an admin, the
    /// server says by its refusal (`403`): the store holds no channel's creator.
    public func renames(thread id: String) -> Bool {
        held(thread: id).map { $0.routine == nil } ?? false
    }

    /// The title a rename to `words` asks for: the words without the blank round them, nil (untitled) where nothing is left.
    public nonisolated static func title(renaming words: String) -> String? {
        let title = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    /// Titles `thread` with `words`, untitled where they are blank (``title(renaming:)``). Nothing is sent while a rename of it is on
    /// its way, or unless the store ``asks``; whether one was sent is answered. The answer places the thread as its own
    /// `thread.changed` does, through the same path, so an event newer than the answer keeps what it said: the last the server says
    /// wins. A refusal (`403` not theirs to rename, `409` a desk, `422` too long) is said in the server's words.
    @discardableResult
    public func rename(thread id: String, to words: String) -> Bool {
        guard asks, threadRenames[id].map({ $0.failed != nil }) ?? true else { return false }
        var rename = ThreadRename(thread: id, title: Self.title(renaming: words))
        rename.mayBeTaken = threadRenames[id]?.mayBeTaken ?? false
        threadRenames[id] = rename
        onChange(.thread)
        spawn { [self] in
            do throws(SailError) {
                let (answer, at) = try await answered(try .renameThread(id, to: rename.title, clientID: ClientID()))
                threadRenames[id] = nil
                place(answer, at: at, answer: true)
                // The terminals' lists name a computer by its thread's title: a computer's thread renamed tells them.
                onChange(answer.computer.kind == .known(.none) ? [.threads, .thread, .children] : [.threads, .thread, .children, .computers])
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = threadRenames[id] else { return }
                guard threadRenameShown == id else {
                    threadRenames[id] = nil
                    return onChange(.thread)
                }
                failing.failed = error
                failing.mayBeTaken = error.tookNothing ? failing.mayBeTaken : true
                threadRenames[id] = failing
                onChange(.thread)
            }
        }
        return true
    }

    /// Whether `thread`, as the stream tells it, gives its computer another title than the one last known: the store's row of it,
    /// else the title it was last told by. The terminals' lists, which name each computer by its thread's title and read nothing from
    /// a thread's change, are then told as a computer's change tells them; a thread with no computer, or told with the title it had,
    /// tells them nothing. A computer's thread first told while the store holds no row of it tells them once, its title not known.
    func retitles(computerOf thread: ChannelThread) -> Bool {
        guard thread.computer.kind != .known(.none) else {
            computerTitles[thread.id] = nil
            return false
        }
        let known = held(thread: thread.id)?.title ?? computerTitles[thread.id]
        computerTitles[thread.id] = thread.title
        return known != thread.title
    }

    /// The title of the rename of `thread` on its way, or failed: `""` for untitled; nil when none is.
    public func title(ofRename id: String) -> String? {
        threadRenames[id].map { $0.title ?? "" }
    }

    /// Where the rename of `thread` stands; nil when none is under way or failed.
    public func outcome(ofRename id: String) -> CommandOutcome? {
        guard let rename = threadRenames[id] else { return nil }
        guard let error = rename.failed else { return .underWay }
        let words = ChatWords.refusal(error) ?? error.description
        return rename.mayBeTaken ? .unconfirmed(words) : .refused(words)
    }

    /// The sheet that renames `thread` shows: it starts clean, a rename of it that failed before let go; one on its way is shown so.
    /// A failure is said only on the sheet that shows its thread.
    public func showRename(of id: String) {
        threadRenameShown = id
        letGoFailedRename(of: id)
    }

    /// The sheet that renames `thread` goes: a rename of it that failed is let go, and one on its way that fails later is let go as
    /// it lands; one the server takes places its thread as any answer does.
    public func letGoRename(of id: String) {
        if threadRenameShown == id { threadRenameShown = nil }
        letGoFailedRename(of: id)
    }

    private func letGoFailedRename(of id: String) {
        guard threadRenames[id]?.failed != nil else { return }
        threadRenames[id] = nil
        onChange(.thread)
    }
}
