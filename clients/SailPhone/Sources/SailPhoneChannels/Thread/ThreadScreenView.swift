import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// A thread: its title and, beside it, People and agents and More in the bar; the conversation (its lines, oldest first, pinned to the
/// newest, older ones read as the person reaches them), the agents queued behind the open turn and the composer. The sub-threads
/// block opens a sub-thread over this one (the system's back goes to this thread again); a sub-thread opened on its own says what
/// it was started from, and goes there.
///
/// It reads the store narrowly: the thread, its messages, its channel and its sub-threads redraw it; an agent's words
/// (`spoken`, every 50 ms) redraw the one line that shows them and nothing else, and no other screen or the drawer.
public struct ThreadScreenView: View {
    private static let kinds: SessionStore.Changed = [.thread, .messages, .threads, .me, .children, .connection]

    private struct Reading: Equatable {
        let atEnd: Bool
        let newest: Int?
        let active: Bool
    }

    private struct Pushed: Hashable {
        let id: String
        /// A sub-thread, which goes back by the system's back; else the parent, a thread to read in its own right.
        let child: Bool
    }

    let session: PhoneSession
    let thread: String
    let fromParent: Bool
    @State private var model: ThreadModel
    @State private var pushed: Pushed?
    /// The screen last drawn, kept while a sub-thread over this one has the store's one open thread.
    @State private var kept = Kept<ThreadScreen>()
    /// The newest line is in sight: the thread is read once it is, and each time a newer one comes while it is.
    @State private var atEnd = false
    /// `-members` on the launch arguments opens the sheet at once, for a screenshot of it.
    @State private var people = CommandLine.arguments.contains("-members")
    @Environment(\.look) private var look
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.threadIsOnTop) private var shown

    public init(session: PhoneSession, thread: String) {
        self.init(session: session, thread: thread, fromParent: false)
    }

    init(session: PhoneSession, thread: String, fromParent: Bool) {
        self.session = session
        self.thread = thread
        self.fromParent = fromParent
        let model = ThreadModel(session: session, id: thread)
        // `-draft TEXT` on the launch arguments puts TEXT in the composer, focused, for a screenshot of the `@` list.
        if let at = CommandLine.arguments.firstIndex(of: "-draft"), CommandLine.arguments.indices.contains(at + 1) {
            model.drafts.keep(CommandLine.arguments[at + 1], for: thread, persist: false)
        }
        _model = State(initialValue: model)
    }

    public var body: some View {
        let _ = session.watch(Self.kinds)
        let live = model.screen()
        // The store holds one thread open: while a sub-thread is on top, this one is drawn as it was (so its place is not lost) and,
        // having no live screen, is not marked read.
        let onTop = shown && pushed == nil
        let screen = kept.show(live, covered: !onTop)
        content(screen)
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(screen?.head?.title ?? "")
            .toolbar { bar(screen) }
            .navigationDestination(item: $pushed) { next in
                ThreadScreenView(session: session, thread: next.id, fromParent: next.child)
            }
            .sheet(isPresented: $people) { MembersSheet(session: session, thread: thread) }
            // The thread is asked for as this screen becomes the one on top (a screen coming back to the top of its path does not always
            // appear again), and again while it is on top and the store holds none: the store lets a thread go by itself. Never
            // because the store is on another thread, which is a screen over this one, or one alone on top of its own path.
            .onChange(of: onTop, initial: true) { _, top in if top { model.open() } }
            .onChange(of: model.wantsThread(onTop: onTop)) { _, wants in if wants { model.openThread() } }
            .onChange(of: model.wantsChannel(onTop: onTop), initial: true) { _, wants in if wants { model.openChannel() } }
            .onChange(of: Reading(atEnd: atEnd, newest: live?.newest, active: scenePhase == .active)) { _, reading in
                if reading.atEnd, reading.active, let live { model.markRead(live) }
            }
            .accessibilityIdentifier("thread-screen")
    }

    @ViewBuilder
    private func content(_ screen: ThreadScreen?) -> some View {
        if let screen {
            VStack(spacing: 0) {
                if !fromParent, let parent = model.parent { ParentStrip(title: parent.title) { pushed = Pushed(id: parent.id, child: false) } }
                ThreadChatView(chat: model.chat(for: screen, atEnd: { atEnd = $0 }) { pushed = Pushed(id: $0, child: true) })
            }
        } else {
            switch model.lack {
            case .reading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("Loading")
            case let .failed(error): ThreadLack(title: "Sail can’t open this thread", words: error.description, again: error.mayTryAgain ? { model.tryAgain() } : nil)
            case .needsUpdate: ThreadLack(title: ChannelConnection.needsUpdate.said ?? "", words: nil, again: nil)
            case .gone: ThreadLack(title: ThreadWords.gone, words: nil, again: nil)
            }
        }
    }

    @ToolbarContentBuilder
    private func bar(_ screen: ThreadScreen?) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { people = true } label: { Image(systemName: "person.2") }
                .tip("People and agents")
                .accessibilityIdentifier("thread-people")
            Menu {
                let done = model.held?.done == true
                Button(done ? PanelWords.reopen : PanelWords.markDone, systemImage: done ? "arrow.uturn.backward" : "checkmark") { model.mark(done: !done) }
                if screen?.composer.canInterrupt == true {
                    Button("Stop the agent", systemImage: "stop.circle", role: .destructive) { model.stop() }
                }
                Button("People and agents", systemImage: "person.2") { people = true }
            } label: { Image(systemName: "ellipsis") }
                .tip(ThreadWords.more)
                .accessibilityIdentifier("thread-more")
        }
    }
}

/// Where a sub-thread opened on its own says what it was started from: a quiet strip under the bar that goes to the parent.
private struct ParentStrip: View {
    let title: String
    let open: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: open) {
            HStack(spacing: Look.Space.s) {
                Image(systemName: "arrow.turn.up.left")
                    .sailSymbol(.s, weight: .medium)
                Text("Started from")
                    .sailText(.small)
                Text(title)
                    .sailText(.small.weighted(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").sailSymbol(.xs, weight: .medium)
            }
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, Look.Space.l)
            .frame(minHeight: Look.Size.bar)
            .frame(maxWidth: .infinity)
            .background(Color(look.surface))
            .overlay(alignment: .bottom) { Rectangle().fill(Color(look.separator)).frame(height: Look.hairline) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Started from \(title)")
        .accessibilityHint("Opens the parent thread")
        .accessibilityIdentifier("thread-parent")
    }
}

/// A thread with nothing to draw but what is said of it: it could not be read, why, and the way to ask again where asking again may
/// mend it; or it is gone, which only the bar's back answers.
private struct ThreadLack: View {
    let title: String
    let words: String?
    let again: (() -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            Text(title)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
            if let words {
                Text(words)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .multilineTextAlignment(.center)
            }
            if let again {
                Button(Said.tryAgain, action: again)
                    .sailText(.labelStrong)
                    .frame(minHeight: Look.Size.bar)
            }
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread-lack")
    }
}

private struct ThreadIsOnTopKey: EnvironmentKey {
    static let defaultValue = true
}

public extension EnvironmentValues {
    /// Whether this thread screen is the one on top of its path and in sight: the one that owns the store's open thread. A shell sets
    /// it false on a screen another covers (a screen pushed over it, or a tab not selected); a screen alone is on top.
    var threadIsOnTop: Bool {
        get { self[ThreadIsOnTopKey.self] }
        set { self[ThreadIsOnTopKey.self] = newValue }
    }
}

/// A value shown while something covers it and it has none of its own: the last one it had. A screen whose sub-thread is open has no
/// live screen (the store's one open thread is the sub-thread's), and drawing a spinner there would lose where the person was reading.
final class Kept<Value> {
    private var last: Value?

    /// `live` where there is one (remembered); else, while `covered`, the last; else nothing, and what was kept is let go.
    func show(_ live: Value?, covered: Bool) -> Value? {
        if let live {
            last = live
            return live
        }
        if covered { return last }
        last = nil
        return nil
    }
}
