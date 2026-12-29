import SailDesign
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// What the gallery shows, from the launch arguments (all after `-fake-chat`):
///
///     -chat-scroll top|bottom        where the thread opens (default bottom)
///     -chat-composer empty|styled|mention|keyboard|long
///                                    the composer's state: a styled draft, an `@` being typed, the keyboard up, a draft past the
///                                    field's tallest
///     -chat-stream                   the last message keeps arriving, word by word
///     -chat-lines N                  N lines of every kind in place of the thread, for measuring
///     -chat-older                    the thread has older lines, which load as the top is reached (with -chat-scroll top)
///     -chat-arrive N                 N lines arrive a moment after it opens (with -chat-scroll top: the jump button counts them)
public struct ChatGalleryOptions: Equatable, Sendable {
    public enum Composer: String, Sendable { case empty, styled, mention, keyboard, long }

    public var top = false
    public var composer = Composer.empty
    public var stream = false
    public var lines: Int?
    public var older = false
    public var arrive = 0

    public init(arguments: [String]) {
        var arguments = arguments.makeIterator()
        while let argument = arguments.next() {
            switch argument {
            case "-chat-scroll": top = arguments.next() == "top"
            case "-chat-composer": composer = arguments.next().flatMap(Composer.init) ?? .empty
            case "-chat-stream": stream = true
            case "-chat-lines": lines = arguments.next().flatMap(Int.init)
            case "-chat-older": older = true
            case "-chat-arrive": arrive = arguments.next().flatMap(Int.init) ?? 0
            default: break
            }
        }
    }
}

/// How far the message that keeps arriving has come, apart so that each word of it draws its row alone.
@MainActor @Observable
private final class Stream {
    var streamed: Int

    init(streamed: Int) {
        self.streamed = streamed
    }

    func line() -> ThreadLine? {
        ThreadLine(key: .speaking, facts: .message(.speaking(by: "Claude Code", text: String(FakeChat.streaming.prefix(streamed)), grouped: false)), names: FakeChat.names)
    }
}

/// A rich thread from hand-made facts with its composer, as the live thread will be drawn: every block, an ask, sub-threads, a
/// queued agent and a message that keeps arriving. Sending appends the message, so the pinning can be seen.
public struct ChatGallery: View {
    private let options: ChatGalleryOptions
    @State private var lines: [ThreadLine]
    @State private var sent = 0
    @State private var stream: Stream
    @State private var older: Int
    @State private var draft: String?
    private let started = ContinuousClock.now

    public init(options: ChatGalleryOptions = ChatGalleryOptions(arguments: ProcessInfo.processInfo.arguments)) {
        self.options = options
        _stream = State(initialValue: Stream(streamed: options.stream ? 0 : 230))
        _lines = State(initialValue: options.lines.map(FakeChat.long) ?? FakeChat.lines(streamed: nil))
        _older = State(initialValue: options.lines != nil ? 3 : options.older ? 1 : 0)
        _draft = State(initialValue: Self.draft(options.composer))
    }

    public var body: some View {
        ChatThreadView(
            thread: FakeChat.thread,
            lines: lines,
            speaking: { [stream, options] in options.lines == nil ? stream.line() : nil },
            older: older > 0,
            activity: options.lines == nil ? FakeChat.activity : nil,
            composer: ComposerFacts(placeholder: "Message, or @ someone"),
            mentions: .members(FakeChat.members),
            drafts: ComposerDrafts(load: { _ in draft }, save: { _, words in draft = words }),
            actions: actions,
            opening: options.top ? .first : .latest,
            autofocus: options.composer == .keyboard || options.composer == .mention || options.composer == .long,
            loadOlder: loadOlder,
            send: { message in send(message.markdown) }
        )
        .navigationTitle("Renewal follow-ups")
        .task(id: options.arrive) {
            guard options.arrive > 0 else { return }
            try? await Task.sleep(for: .seconds(1.5))
            for index in 0 ..< options.arrive {
                send("Another line that arrived, number \(index + 1).")
            }
        }
        .task(id: options.stream) {
            guard options.stream else { return }
            while stream.streamed < FakeChat.streaming.count {
                try? await Task.sleep(for: .milliseconds(60))
                stream.streamed += 3
            }
        }
    }

    private var actions: ChatActions {
        var actions = ChatActions()
        actions.answer = { key, _ in
            lines = lines.map { line in
                guard line.key == key, case let .ask(facts) = line.facts else { return line }
                return ThreadLine(key: key, facts: .ask(facts.standing(.answered("Maya allowed it"))), comment: line.comment, names: line.names)
            }
        }
        actions.toggleSteps = { key in
            lines = lines.map { line in
                guard line.key == key, case let .message(.steps(steps)) = line.facts else { return line }
                return ThreadLine(key: key, facts: .message(.steps(.init(count: steps.count, worked: steps.worked, open: !steps.open, lines: steps.lines))))
            }
        }
        return actions
    }

    private func send(_ markdown: String) {
        sent += 1
        lines.append(ThreadLine(key: .message("sent\(sent)"), facts: .message(.mine(by: "Maya Okafor", at: "now", text: markdown, sending: .sent, grouped: false)), names: FakeChat.names))
    }

    /// Older lines come from the past: a page of them, a moment after they are asked for.
    private func loadOlder() {
        guard older > 0 else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            let page = FakeChat.long(20).map { line in
                ThreadLine(key: .message("older\(older)-\(line.key)"), facts: line.facts, names: line.names)
            }
            lines = page + lines
            older -= 1
        }
    }

    private static func draft(_ composer: ChatGalleryOptions.Composer) -> String? {
        switch composer {
        case .empty, .keyboard: nil
        case .styled: "Thanks <@p-jon>, that is **done**. Next, run `swift test` and check the _result_.\n\n- send the terms\n- ask <@p-ada> to review\n\n> Northwind ends on 31 January"
        case .mention: "Can you ask @ra"
        case .long: (1 ... 12).map { "Line \($0) of a long message that wraps once it is long enough to." }.joined(separator: "\n")
        }
    }
}
