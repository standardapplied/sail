import SailAPI
import SailDesign
import SailPhoneSession
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A new thread: the channel it starts in (picked first when the page is opened from the drawer's pencil, fixed when it is opened
/// from a channel), an optional title, the agent that should answer (the channel's own default unless one is asked for), and the first
/// message in the thread's composer. Sending shows the start at once; the page opens the thread when the channel holds it, and says
/// why if the server did not take it, with the way to try again or to write again.
public struct NewThreadView: View {
    let session: PhoneSession
    let fixed: Bool
    let onStarted: (String) -> Void
    let onCancel: (() -> Void)?
    @State private var model: NewThreadModel
    @State private var title = ""
    @State private var agent: String?
    @State private var picking = false
    @State private var restored = 0
    @Environment(\.look) private var look

    /// `channel` is where the thread starts; nil, the person picks. `onStarted` is given the thread's id once the channel holds it;
    /// `onCancel` present, the page has a Cancel (it is a sheet).
    public init(session: PhoneSession, channel: String?, onStarted: @escaping (String) -> Void, onCancel: (() -> Void)? = nil) {
        self.session = session
        fixed = channel != nil
        self.onStarted = onStarted
        self.onCancel = onCancel
        _model = State(initialValue: NewThreadModel(session: session, channel: channel))
    }

    public var body: some View {
        if let onCancel {
            NavigationStack { page.toolbar { SheetClose("Cancel", action: onCancel) } }
        } else {
            page
        }
    }

    private var page: some View {
        Watching(session, [.threads, .me, .connection, .people]) { _ in
            let phase = model.phase
            VStack(spacing: 0) {
                form
                Spacer(minLength: 0)
                status(phase)
                ComposerView(
                    thread: SessionDrafts.newThread(in: model.channel), facts: ComposerFacts(model.spec), mentions: model.mentions, drafts: ComposerDrafts(session.drafts),
                    autofocus: model.channel != nil, send: { words in send(words) }, stop: {}
                ) { EmptyView() }
                .id(restored)
                .padding(.horizontal, Look.Space.m)
                .padding(.bottom, Look.Space.s)
                .disabled(phase == .sending)
            }
            .onChange(of: phase, initial: true) { _, phase in
                if case let .opened(id) = phase { onStarted(id) }
            }
        }
        .background(Color(look.surface))
        .navigationTitle("New thread")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $picking) { ChannelPicker(session: session) { model.choose($0); picking = false } }
        .task(id: model.channel) { if let channel = model.channel { session.store.open(channel: channel) } }
        .accessibilityIdentifier("new-thread")
    }

    private var form: some View {
        VStack(spacing: 0) {
            line {
                Button { if !fixed { picking = true } } label: {
                    HStack(spacing: Look.Space.s) {
                        Text("In").sailText(.label).foregroundStyle(Color(look.textSecondary))
                        Text(model.channelRow.map { "# " + $0.name } ?? "Choose a channel")
                            .sailText(.labelStrong)
                            .foregroundStyle(Color(look.text))
                        Spacer(minLength: 0)
                        if !fixed { Image(systemName: "chevron.up.chevron.down").sailSymbol(.xs).foregroundStyle(Color(look.textTertiary)) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!fixed && model.started == nil)
                .accessibilityIdentifier("new-thread-channel")
            }
            line {
                TextField("Title (optional)", text: $title)
                    .sailText(.label)
                    .submitLabel(.next)
                    .accessibilityIdentifier("new-thread-title")
            }
            if !model.agents.isEmpty {
                line {
                    Menu {
                        Picker("Agent", selection: $agent) {
                            Text(model.channelRow?.defaultAgent.flatMap { id in model.agents.first { $0.id == id }?.name }.map { "\($0) (default)" } ?? "No one in particular").tag(String?.none)
                            ForEach(model.agents, id: \.id) { member in Text(member.name).tag(Optional(member.id)) }
                        }
                    } label: {
                        HStack(spacing: Look.Space.s) {
                            Text("Agent").sailText(.label).foregroundStyle(Color(look.textSecondary))
                            Text(model.agents.first { $0.id == agent }?.name ?? "Default").sailText(.labelStrong).foregroundStyle(Color(look.text))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.up.chevron.down").sailSymbol(.xs).foregroundStyle(Color(look.textTertiary))
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("new-thread-agent")
                }
            }
        }
    }

    private func line(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(.horizontal, Look.Space.l)
            .frame(minHeight: Look.Size.bar)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(look.separator)).frame(height: Look.hairline) }
    }

    @ViewBuilder
    private func status(_ phase: NewThreadModel.Phase) -> some View {
        switch phase {
        case .sending:
            HStack(spacing: Look.Space.s) {
                ProgressView()
                Text("Starting the thread…").sailText(.small).foregroundStyle(Color(look.textSecondary))
            }
            .frame(minHeight: Look.Size.bar)
        case let .failed(words, maybeTaken):
            VStack(spacing: Look.Space.s) {
                Text(words).sailText(.small).foregroundStyle(Color(look.error)).multilineTextAlignment(.center)
                HStack(spacing: Look.Space.l) {
                    Button(maybeTaken ? "Ask again" : Said.tryAgain) { model.again() }
                    Button("Edit") { edit() }
                }
                .sailText(.labelStrong)
                .frame(minHeight: Look.Size.bar)
            }
            .padding(.horizontal, Look.Space.l)
        case .writing, .opened:
            EmptyView()
        }
    }

    private func send(_ words: String) {
        session.drafts.drop(SessionDrafts.newThread(in: model.channel))
        lastWords = words
        model.start(words, title: title, agent: agent)
    }

    /// The words that were sent, to write again after a start that failed.
    @State private var lastWords = ""

    private func edit() {
        model.discard()
        session.drafts.keep(lastWords, for: SessionDrafts.newThread(in: model.channel))
        restored += 1
    }
}

/// The channels to start a thread in, as a list that searches: hundreds are as quick as a few.
private struct ChannelPicker: View {
    let session: PhoneSession
    let choose: (String) -> Void
    @State private var query = ""
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Watching(session, .me) { store in
                let channels = (store.me?.channels ?? []).filter { query.isEmpty || $0.name.localizedStandardContains(query) }
                List(channels) { channel in
                    Button { choose(channel.id) } label: {
                        HStack(spacing: Look.Space.s) {
                            Text("#").sailText(.label).foregroundStyle(Color(look.textSecondary)).accessibilityHidden(true)
                            Text(channel.name).sailText(.label).foregroundStyle(Color(look.text)).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pickRow(on: look.surface)
                }
                .pickList(on: look.surface)
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            }
            .navigationTitle("Choose a channel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { SheetClose("Cancel") { dismiss() } }
        }
        .presentationDetents([.large])
    }
}
