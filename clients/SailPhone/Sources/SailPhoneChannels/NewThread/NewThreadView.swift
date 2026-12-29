import SailAPI
import SailDesign
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI
import UIKit

/// A new thread: a page pushed as a thread is, laid out as the thread it becomes. Its head says "New thread" in the quiet ink where
/// a thread's title stands, with the channel under it once one is chosen; the page is empty but for one line of where the thread
/// starts and who answers; over the thread's own composer, chips choose the channel and the agent, each in a short sheet. Sending
/// shows the start at once; once the channel holds it, the page, while it is on top, opens the thread and becomes it in place
/// (`onStarted`) as soon as it is read or after a short wait (the thread's page then says it is loading); if the server did not take
/// it, it says why over the composer with the words given back to it. The start is the session's (``NewThreadStarts``): a page drawn
/// again finds it, and one gone leaves it to be settled there.
///
/// No title is asked for: the server takes a thread's title from its first message. Mentions in the words bring people and agents
/// in, so there is no chip for that.
public struct NewThreadView: View {
    /// What a chip has opened.
    enum Choosing: String, Identifiable {
        case channel, agent
        var id: String { rawValue }
    }

    let session: PhoneSession
    /// Whose draft the composer keeps: the channel the page was opened in (none, from Home or the drawer), whatever is chosen
    /// since, so leaving the page and coming back the same way finds the words.
    let draftKey: String
    /// The page in the shell's path.
    let destination: PhoneDestination
    let onStarted: (String) -> Void
    /// Words a launch sends as soon as the channel's members are read.
    let sends: String?
    @State private var model: NewThreadModel
    @State private var choosing: Choosing?
    /// The composer is focused on arrival, unless the page opens with a sheet up.
    private let autofocus: Bool
    /// Bumped to make the composer read its draft again: the words of a start the server did not take, given back.
    @State private var restored = 0
    /// The launch's words were sent.
    @State private var launched = false
    @Environment(\.look) private var look
    @Environment(\.threadIsOnTop) private var onTop
    @Environment(\.phoneShell) private var shell

    /// How long a page whose thread is made waits for its read before it becomes the thread anyway.
    static let readGrace = Duration.seconds(1)

    /// What the swap waits on: the page on top, the thread made and whether it is read.
    private struct Swap: Equatable {
        let onTop: Bool
        let made: String?
        let read: Bool
    }

    /// `channel` is where the thread starts; nil, the person picks. `onStarted` is given the thread's id once it is read, for the page to
    /// become it. `choosing` opens with that chip's sheet up and `sends` sends its words at once (a launch's).
    public init(session: PhoneSession, channel: String?, choosing: String? = nil, sends: String? = nil, onStarted: @escaping (String) -> Void) {
        self.session = session
        self.sends = sends
        draftKey = SessionDrafts.newThread(in: channel)
        destination = .newThread(channel: channel)
        self.onStarted = onStarted
        _model = State(initialValue: NewThreadModel(session: session, channel: channel))
        _choosing = State(initialValue: choosing.flatMap(Choosing.init(rawValue:)))
        autofocus = choosing == nil
    }

    public var body: some View {
        Watching(session, [.threads, .thread, .me, .connection, .people]) { _ in
            let phase = model.phase
            NewThreadLede(lede: model.lede)
                .overlay(alignment: .bottom) {
                    NewThreadStatus(phase: phase, note: model.note, again: { model.again() }, letGo: { model.letGo() }).easesSteps(on: phase)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { composer() }
                // Asked again each time it turns true: the page comes on top, the thread is made, the store asks again after a break.
                .onChange(of: model.wantsOpen(onTop: onTop), initial: true) { _, wants in if wants { model.openMade(onTop: onTop) } }
                .onChange(of: Swap(onTop: onTop, made: model.made, read: model.madeIsRead), initial: true) { _, swap in
                    if swap.read, let made = swap.made { become(made) }
                }
                .task(id: onTop ? model.made : nil) {
                    guard onTop, let made = model.made, (try? await Task.sleep(for: Self.readGrace)) != nil else { return }
                    become(made)
                }
                .onChange(of: phase) { old, new in reload(from: old, to: new) }
                .haptic(.sent, trigger: phase) { _, new in new == .sending }
                .haptic(.refused, trigger: phase) { _, new in if case .failed = new { true } else { false } }
                .onChange(of: model.membersRead, initial: true) { _, read in
                    guard read, let sends, !launched else { return }
                    launched = true
                    model.start(sends)
                }
        }
        .background(Color(look.ground))
        .navigationTitle(NewThreadWords.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .principal) { NewThreadHead(channel: model.channelRow?.name) } }
        .barGround()
        .sheet(item: $choosing) { sheet($0) }
        .task(id: model.channel) { if let channel = model.channel { session.store.open(channel: channel) } }
        .onAppear { session.starts.show(draftKey) }
        // Gone from the path (Back), not drawn again: the start is the session's to settle from now on.
        .onDisappear { if shell?.holds(destination) != true { session.starts.leave(draftKey) } }
        .accessibilityIdentifier("new-thread")
    }

    private func composer() -> some View {
        let busy = model.busy
        return ComposerView(
            thread: draftKey, facts: ComposerFacts(model.spec, unsendable: model.unsendable), mentions: model.mentions, references: model.finder.source,
            drafts: ComposerDrafts(session.drafts), autofocus: autofocus, send: { (message: ComposerMessage) -> Void in model.start(message) }, stop: {}
        ) {
            NewThreadChips(channel: model.channelRow?.name, answers: answers, chooseChannel: { open(.channel) }, chooseAgent: { open(.agent) })
                .disabled(busy)
        }
        .id(restored)
        .disabled(busy)
        .background(Color(look.ground))
    }

    /// A chip's sheet, with the keyboard put away first: it would stand over the sheet's list.
    private func open(_ sheet: Choosing) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        choosing = sheet
    }

    /// The answer chip, once the channel's members are read and it has agents to choose from.
    private var answers: NewThreadChips.Answers? {
        guard model.membersRead, !model.agents.isEmpty else { return nil }
        return model.answering.map { .agent($0) } ?? .nobody
    }

    @ViewBuilder
    private func sheet(_ choosing: Choosing) -> some View {
        switch choosing {
        case .channel:
            Watching(session, .me) { _ in
                NewThreadChooser(
                    title: NewThreadWords.channelSheet, prompt: NewThreadWords.searchChannels, items: model.channels,
                    matches: { channel, query in channel.name.localizedStandardContains(query) },
                    isChosen: { $0.id == model.channel }, choose: { model.choose($0.id) }
                ) { channel, chosen in ChannelChoiceRow(name: channel.name, chosen: chosen) }
            }
            .accessibilityIdentifier("new-thread-channels")
        case .agent:
            Watching(session, [.threads, .me, .people]) { _ in
                NewThreadChooser(
                    title: NewThreadWords.agentSheet, prompt: NewThreadWords.searchAgents, items: agentChoices,
                    matches: { choice, query in (choice.member?.name ?? NewThreadWords.noOne).localizedStandardContains(query) },
                    isChosen: { $0.member?.id == model.answering?.id }, choose: { model.choose(agent: $0.member?.id) }
                ) { choice, chosen in AgentChoiceRow(choice: choice, chosen: chosen) }
            }
            .accessibilityIdentifier("new-thread-agents")
        }
    }

    /// The channel's agents, its default marked; led by "No agent" where it has no default, which is then the choice.
    private var agentChoices: [AgentChoice] {
        let fallback = model.defaultAgent
        let agents = model.agents.map { AgentChoice(member: $0, isDefault: $0.id == fallback?.id) }
        return fallback == nil ? [AgentChoice(member: nil, isDefault: false)] + agents : agents
    }

    /// The page becomes the thread `id`, in place, while it is on top: never while out of sight.
    private func become(_ id: String) {
        guard onTop else { return }
        model.becameThread()
        onStarted(id)
    }

    /// The composer reads the draft again as the start fails or is let go: the words sent are the draft until the thread is made.
    private func reload(from old: NewThreadModel.Phase, to new: NewThreadModel.Phase) {
        switch new {
        case .failed: restored += 1
        case .writing where old != .writing: restored += 1
        case .writing, .sending, .made: break
        }
    }
}

/// The page's head, where a thread's title and channel stand and as they are set, leading beside Back: "New thread" in the quiet
/// ink (it is no title), the channel under it. The channel's line is held while there is none, so the head does not move when one is
/// chosen, nor when the page becomes the thread.
struct NewThreadHead: View {
    let channel: String?
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(NewThreadWords.title)
                .sailText(.labelStrong)
                .foregroundStyle(Color(look.textTertiary))
                .lineLimit(1)
            Text("# " + (channel ?? ""))
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .lineLimit(1)
                .opacity(channel == nil ? 0 : 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(channel.map { NewThreadWords.title + ", in " + $0 } ?? NewThreadWords.title)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The empty page's one line, centred: where the thread starts, in the serif, and who answers it under that. The second line's
/// place is held while who answers is not known, so the first does not move when it is.
private struct NewThreadLede: View {
    let lede: (title: String, words: String)
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.xs) {
            Text(lede.title)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
            Text(lede.words.isEmpty ? " " : lede.words)
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .accessibilityHidden(lede.words.isEmpty)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Over the composer: the start on its way; why the server did not take it, with Ask again and Discard and edit where it may have
/// taken it after all; or what became of a start the page no longer holds. Each fades into the next.
private struct NewThreadStatus: View {
    let phase: NewThreadModel.Phase
    let note: NewThreadModel.Note?
    let again: () -> Void
    let letGo: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Group { said }.arrives()
    }

    @ViewBuilder private var said: some View {
        switch phase {
        case .sending, .made:
            TouchBusyLine(NewThreadWords.starting)
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .frame(minHeight: Look.Size.bar)
        case let .failed(words, maybeTaken):
            VStack(spacing: Look.Space.xs) {
                Text(words).sailText(.small).foregroundStyle(Color(look.error))
                if maybeTaken {
                    Text(NewThreadWords.unconfirmed).sailText(.small).foregroundStyle(Color(look.textSecondary))
                    HStack(spacing: Look.Space.l) {
                        Button(NewThreadWords.askAgain, action: again)
                            .accessibilityIdentifier("new-thread-again")
                        Button(NewThreadWords.letGo, action: letGo)
                            .accessibilityIdentifier("new-thread-let-go")
                    }
                    .sailText(.labelStrong)
                    .foregroundStyle(Color(look.text))
                    .frame(minHeight: Look.Size.bar)
                    .buttonStyle(.dim)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, Look.Space.xl)
            .padding(.bottom, Look.Space.s)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("new-thread-failed")
        case .writing:
            if let note { NoteLine(note: note) }
        }
    }
}

/// What became of a start the page no longer holds, in a line over the composer.
private struct NoteLine: View {
    let note: NewThreadModel.Note
    @Environment(\.look) private var look

    var body: some View {
        let (words, refused) = switch note {
        case let .refused(said): (NewThreadWords.refusedEarlier(said), true)
        case let .mayBeMade(channel): (NewThreadWords.mayBeMade(channel), false)
        case let .wasMade(channel): (NewThreadWords.wasMade(channel), false)
        }
        Text(words)
            .sailText(.small)
            .foregroundStyle(refused ? Color(look.error) : Color(look.textSecondary))
            .multilineTextAlignment(.center)
            .padding(.horizontal, Look.Space.xl)
            .padding(.bottom, Look.Space.s)
            .accessibilityIdentifier("new-thread-note")
    }
}

extension ComposerFacts {
    /// A new thread's composer: the thread's own, with why Send is off said on it.
    init(_ spec: ThreadComposerSpec, unsendable: String?) {
        self.init(spec)
        self.unsendable = unsendable
    }
}
