import SailDesign
import SailPanels
import SailSession
import SailTouchLook
import SwiftUI

/// A thread's conversation with what stands under it: the line that says what is happening in it and the composer, over the conversation's own scroll view so
/// the keyboard lifts them and the lines follow. Pure over its facts: what the person does leaves by closure.
public struct ChatThreadView: View {
    private let thread: String
    private let lines: [ThreadLine]
    private let quiet: String?
    private let speaking: @MainActor () -> ThreadLine?
    private let working: String?
    private let older: Bool
    private let olderFailed: String?
    private let activity: ActivityLine?
    private let composer: ComposerFacts
    private let mentions: MentionSource
    private let references: ReferenceSource
    private let drafts: ComposerDrafts
    private let actions: ChatActions
    private let opening: ConversationView.Opening
    private let autofocus: Bool
    private let loadOlder: () -> Void
    private let atEnd: (Bool) -> Void
    private let send: (ComposerMessage) -> Void
    private let stop: () -> Void
    private let waiting: Bool
    /// The skeleton showed while the lines were first read: they fade in where it stood.
    @State private var arrived = false
    @Environment(\.look) private var look

    /// The conversation's shape while its thread is first read: messages of a line or a few, as its rows draw them.
    public static let skeleton: [SkeletonRow] = [.message(lines: 2), .message(lines: 1), .message(lines: 3), .message(lines: 1)]
    /// What VoiceOver hears while it is.
    public static let reading = "Reading the thread"

    /// `speaking` is read by the conversation's last row alone (``ConversationView``), so it is passed on unread.
    public init(
        thread: String, lines: [ThreadLine], quiet: String? = nil, speaking: @escaping @MainActor () -> ThreadLine? = { nil }, working: String? = nil, older: Bool = false, olderFailed: String? = nil, activity: ActivityLine? = nil,
        composer: ComposerFacts, mentions: MentionSource = .none, references: ReferenceSource = .none, drafts: ComposerDrafts = .none, actions: ChatActions = ChatActions(),
        opening: ConversationView.Opening = .latest, autofocus: Bool = false, loadOlder: @escaping () -> Void = {}, atEnd: @escaping (Bool) -> Void = { _ in },
        send: @escaping (ComposerMessage) -> Void, stop: @escaping () -> Void = {}, waiting: Bool = false
    ) {
        self.waiting = waiting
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
        self.references = references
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
        conversation
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ComposerView(thread: thread, facts: composer, mentions: mentions, references: references, drafts: drafts, autofocus: autofocus, send: send, stop: stop) {
                    // Inside the composer's inset, so the conversation's bottom follows the line as it does the composer.
                    if let activity {
                        ActivityLineView(activity, open: actions.activity, parent: actions.parent)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(.easeOut(duration: Look.Timing.panel), value: activity == nil)
                .background(Color(look.ground))
                .toastFloor()
            }
            .barGround()
            .scrollEdgeEffectStyle(.hard, for: .top)
    }

    /// The lines; while they are first read (`waiting`), their skeleton in their place, the composer under it already where it
    /// stays, so nothing moves when they come.
    @ViewBuilder
    private var conversation: some View {
        if waiting {
            TouchLoader(Self.skeleton, waitsOn: PanelWords.waitingForServer, said: Self.reading) { arrived = true }
                .padding(.horizontal, Look.Space.l)
                .padding(.top, ConversationMeasure.gap)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(look.ground))
        } else {
            ConversationView(lines: lines, quiet: quiet, speaking: speaking, working: working, older: older, olderFailed: olderFailed, loadOlder: loadOlder, actions: actions, opening: opening, atEnd: atEnd)
                .transition(TouchLoader.arrival(arrived))
        }
    }
}
