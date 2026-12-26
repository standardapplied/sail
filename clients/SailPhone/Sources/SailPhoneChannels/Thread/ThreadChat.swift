import SailAPI
import SailChat
import SailPhoneSession
import SailDesign
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// What the conversation view of a thread is given: the thread's lines and what stands under them as plain facts, and what the person
/// does as closures. It is the seam between this target, which owns the store and the screens, and the chat kit (`SailTouchChat`),
/// whose views draw it and hold no store.
struct ThreadChat {
    let thread: String
    let lines: [ThreadLine]
    /// On a routine's desk, its quiet checks since its newest loud run, in words, said after the lines.
    let quiet: String?
    /// The agent's open turn so far, read apart because its words change every frame: reading it in a view's body is what redraws
    /// that body for them.
    let speaking: () -> ThreadLine?
    /// The name of an agent whose turn is open with nothing said yet.
    let working: String?
    let older: Bool
    /// Why the last read of older messages failed, said at the top with Try again.
    let olderFailed: String?
    /// The line over the composer, none while nothing is happening.
    let activity: ActivityLine?
    let composer: ComposerFacts
    let mentions: MentionSource
    let references: ReferenceSource
    let drafts: ComposerDrafts
    let actions: ChatActions
    let loadOlder: @MainActor () -> Void
    let send: @MainActor (ComposerMessage) -> Void
    let stop: @MainActor () -> Void
    /// Told whether the newest line is in sight, which marking the thread read waits on.
    let atEnd: @MainActor (Bool) -> Void
    /// The thread is first being read: its lines' skeleton stands in their place, over the composer.
    var waiting = false
}

/// The kit's conversation and composer over a thread: the lines, the line that says what is happening, the composer with its `@`
/// list. The agent's words are read in the inner view alone, so each frame of them redraws that view and the speaking line, not the
/// screen that holds it.
struct ThreadChatView: View {
    let chat: ThreadChat
    /// The composer is focused as the thread shows.
    var autofocus = false

    var body: some View {
        Speaking(chat: chat, autofocus: autofocus)
    }
}

private struct Speaking: View {
    let chat: ThreadChat
    let autofocus: Bool

    var body: some View {
        ChatThreadView(
            thread: chat.thread, lines: chat.lines, quiet: chat.quiet, speaking: chat.speaking(), working: chat.working, older: chat.older, olderFailed: chat.olderFailed, activity: chat.activity,
            composer: chat.composer, mentions: chat.mentions, references: chat.references, drafts: chat.drafts, actions: chat.actions, autofocus: autofocus, loadOlder: chat.loadOlder, atEnd: chat.atEnd,
            send: chat.send, stop: chat.stop, waiting: chat.waiting
        )
    }
}

extension ComposerFacts {
    init(_ spec: ThreadComposerSpec) {
        self.init(placeholder: ThreadWords.compactMessage, label: spec.placeholder, canPost: spec.canPost, canInterrupt: spec.canInterrupt, notice: spec.notice)
    }
}

extension ComposerDrafts {
    /// The kit's drafts over the ones kept here: read when the composer opens on a thread, written as the words change.
    @MainActor
    init(_ drafts: SessionDrafts) {
        self.init(load: { drafts.draft(for: $0) }, save: { drafts.keep($1, for: $0) })
    }
}

extension MentionSource {
    /// The `@` list over a channel's members: those `Mentions.listed` offers for what is typed (all of them for none), in the
    /// order the members list has them; and a member's name by its id, for a kept draft's mentions.
    @MainActor
    init(members: [Member], me: String?, agents: Set<String>?) {
        let picks = Mentions.candidates(members, me: me)
        // A company agent is listed as a person is (the Mac's own list offers it so), and drawn with an agent's mark.
        let company = Set(members.filter { $0.kind == .known(.companyAgent) }.map(\.id))
        self.init(
            candidates: { typed in
                Mentions.listed(picks, typed: typed, named: [], agents: agents).rows.map { pick in
                    MentionCandidate(id: pick.id, name: pick.name, agent: pick.agent || company.contains(pick.id))
                }
            },
            name: { id in members.first { $0.id == id }?.name }
        )
    }
}
