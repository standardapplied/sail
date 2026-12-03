import SailAPI
import SailChat
import SailDesign
import SailTouch
import SailWorkbench
import UIKit

/// A chat, pushed over the list it was opened from, its title the chat's own: the conversation as
/// the kit's model has it, a row a view, the working line under the last row while a turn runs,
/// then what the chat says of itself (reconnecting, ended). It follows the chat while it is on
/// screen and draws what changed once a layout, however many reads came.
@MainActor
public final class ChatScreen: UIViewController {
    public let conversation: ChatConversation
    public let transcript: Transcript
    public let working: WorkingLine
    /// How many times it drew.
    public private(set) var draws = 0
    /// The time the working line counts to: the clock's, unless a drive gives its own.
    public var now: @MainActor () -> Date = { Date() } {
        didSet { changed() }
    }

    private let line: SessionLine
    private let readers: ChatReaders
    private let type: TouchType
    private let device: Device
    private var shown: [Int64: (row: ChatModel.Row, view: UIView)] = [:]
    private var said: [ChatLine: QuietLine] = [:]
    private var sending: [MessageBubble] = []
    private var stale = true
    private var ticker: Timer?

    /// The chat `line` lists, read through `readers` as `person`.
    public init(_ line: SessionLine, agent: AgentStart, person: String, client: @escaping @MainActor () -> SailClient?, readers: ChatReaders, on device: Device, type: TouchType) {
        self.line = line
        self.readers = readers
        self.type = type
        self.device = device
        let conversation = ChatConversation(chat: line.id, place: line.place, agent: agent, client: client)
        conversation.person = { person }
        self.conversation = conversation
        transcript = Transcript(type: type)
        working = WorkingLine(type: type)
        super.init(nibName: nil, bundle: nil)
        title = line.name
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("ChatScreen is made in code")
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ground { $0.canvas }
        view.addSubview(transcript)
        transcript.fill(view)
        conversation.onChange = { [weak self] in self?.changed() }
    }

    override public func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        follow()
    }

    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        conversation.stopFollowing()
        tick(false)
    }

    /// Reads the chat from the last item it took: on screen, and again when the app is back in
    /// front, where the read under way may have died with the connection.
    public func follow() {
        conversation.follow(readers)
    }

    private func changed() {
        stale = true
        viewIfLoaded?.setNeedsLayout()
    }

    override public func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if stale { draw() }
    }

    private func draw() {
        stale = false
        draws += 1
        let model = conversation.model, turn = conversation.working
        title = model.title ?? line.name
        var rows: [UIView] = [], gaps: [Double] = [], kept: [Int64: (row: ChatModel.Row, view: UIView)] = [:]
        for (index, row) in model.rows.enumerated() where index != turn?.row {
            let view = view(of: row)
            kept[row.id] = (row, view)
            rows.append(view)
            let listed = row.kind.listed && model.rows.indices.contains(index + 1) && model.rows[index + 1].kind.listed
            gaps.append(listed ? ConversationMeasure.listedGap : ConversationMeasure.gap)
        }
        shown = kept
        sending = model.pending.enumerated().map { index, words in
            sending.indices.contains(index) && sending[index].words == words ? sending[index] : MessageBubble(words, pending: true, type: type)
        }
        rows += sending as [UIView]
        if let turn {
            working.show(words: turn.words, target: turn.target, time: ChatWords.elapsed(since: turn.since, now: now()))
            rows.append(working)
        }
        let lines = foot(model)
        said = said.filter { lines.contains($0.key) }
        rows += lines.map { line -> UIView in
            let view = said[line] ?? QuietLine(line, type: type)
            said[line] = view
            return view
        }
        transcript.show(rows, gaps: gaps + Array(repeating: ConversationMeasure.gap, count: rows.count - gaps.count))
        conversation.drawn()
        tick(turn != nil)
    }

    /// What the chat says of itself under its rows: what was not sent or is reconnecting, each
    /// once; that it is gone, in the server's words; that it has ended.
    private func foot(_ model: ChatModel) -> [ChatLine] {
        let notices = conversation.notices.map { ChatLine(words: $0.words, tone: $0.tone) }
        let gone = model.gone.map { ChatLine(words: $0.message, tone: .error) }
        let ended = model.ended && model.gone == nil ? ChatLine(words: ChatWords.ended, tone: .tertiary) : nil
        return notices + [gone, ended].compactMap { $0 }
    }

    /// The view of `row`: the one it has while the row is as drawn, the agent's text shown again
    /// in place as it streams, else a new one.
    private func view(of row: ChatModel.Row) -> UIView {
        if let had = shown[row.id] {
            if had.row == row { return had.view }
            if case let .text(text) = row.kind, let body = had.view as? AgentText {
                body.show(text)
                return body
            }
        }
        let harness = conversation.agent.display
        switch row.kind {
        case let .said(words): return MessageBubble(words, type: type)
        case let .text(text): return AgentText(text, type: type)
        case let .tool(tool): return ToolLine(words: tool.call.words, target: ChatWords.target(tool.call.detail), outcome: ChatWords.outcome(tool), failed: tool.state == .failed, type: type)
        case let .request(request) where request.asksOnACard:
            return QuietLine(ChatWords.cardLine(request, harness: harness, person: conversation.person(), on: device), type: type)
        case .request, .note:
            return QuietLine(ChatWords.line(row.kind, harness: harness, person: conversation.person(), on: device) ?? ChatLine(words: "", tone: .tertiary), type: type)
        case let .failed(failed): return QuietLine(failed.words, .error, type: type)
        case .signedOut: return QuietLine(ChatWords.signedOut(harness), .secondary, type: type)
        }
    }

    /// The working line's time moves once a second while a turn runs, and at no other time.
    private func tick(_ working: Bool) {
        guard working else {
            ticker?.invalidate()
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: Look.Timing.second, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }
}

/// The agent's text as a row: its blocks, and under them that it was cut for length where it was.
@MainActor
final class AgentText: UIStackView {
    let body: MessageBody
    private let type: TouchType

    init(_ text: ChatModel.Text, type: TouchType) {
        self.type = type
        body = MessageBody(type: type)
        super.init(frame: .zero)
        axis = .vertical
        spacing = ConversationMeasure.blockGap
        addArrangedSubview(body)
        show(text)
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("AgentText is made in code")
    }

    func show(_ text: ChatModel.Text) {
        body.show(text.blocks.blocks)
        arrangedSubviews.dropFirst().forEach { $0.removeFromSuperview() }
        if text.clipped { addArrangedSubview(QuietLine(ChatWords.clipped, .tertiary, type: type)) }
    }
}
