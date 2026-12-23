import SailDesign
import SailSession
import SailTouchLook
import SwiftUI

/// A thread's conversation with what stands under it: the line that says what is happening in it and the composer, over the conversation's own scroll view so
/// the keyboard lifts them and the lines follow. Pure over its facts: what the person does leaves by closure.
public struct ChatThreadView: View {
    private let thread: String
    private let lines: [ThreadLine]
    private let quiet: String?
    private let speaking: ThreadLine?
    private let working: String?
    private let older: Bool
    private let olderFailed: String?
    private let activity: ActivityLine?
    private let composer: ComposerFacts
    private let mentions: MentionSource
    private let drafts: ComposerDrafts
    private let actions: ChatActions
    private let opening: ConversationView.Opening
    private let autofocus: Bool
    private let loadOlder: () -> Void
    private let atEnd: (Bool) -> Void
    private let send: (String) -> Void
    private let stop: () -> Void
    @Environment(\.look) private var look

    public init(
        thread: String, lines: [ThreadLine], quiet: String? = nil, speaking: ThreadLine? = nil, working: String? = nil, older: Bool = false, olderFailed: String? = nil, activity: ActivityLine? = nil,
        composer: ComposerFacts, mentions: MentionSource = .none, drafts: ComposerDrafts = .none, actions: ChatActions = ChatActions(),
        opening: ConversationView.Opening = .latest, autofocus: Bool = false, loadOlder: @escaping () -> Void = {}, atEnd: @escaping (Bool) -> Void = { _ in },
        send: @escaping (String) -> Void, stop: @escaping () -> Void = {}
    ) {
        self.thread = thread
        self.lines = lines
        self.quiet = quiet
        self.speaking = speaking
        self.working = working
        self.older = older
        self.olderFailed = olderFailed
        self.activity = activity
        self.composer = composer
        self.mentions = mentions
        self.drafts = drafts
        self.actions = actions
        self.opening = opening
        self.autofocus = autofocus
        self.loadOlder = loadOlder
        self.atEnd = atEnd
        self.send = send
        self.stop = stop
    }

    public var body: some View {
        ConversationView(lines: lines, quiet: quiet, speaking: speaking, working: working, older: older, olderFailed: olderFailed, loadOlder: loadOlder, actions: actions, opening: opening, atEnd: atEnd)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ComposerView(thread: thread, facts: composer, mentions: mentions, drafts: drafts, autofocus: autofocus, send: send, stop: stop) {
                    // Inside the composer's inset, so the conversation's bottom follows the line as it does the composer.
                    if let activity {
                        ActivityLineView(activity, open: actions.activity, parent: actions.parent)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(.easeOut(duration: Look.Timing.panel), value: activity == nil)
                .background(Color(look.surface))
            }
            // The bar has its own ground, so nothing of the conversation reads through it; the lines go under its hairline.
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color(look.surface), for: .navigationBar)
            .scrollEdgeEffectStyle(.hard, for: .top)
    }
}
