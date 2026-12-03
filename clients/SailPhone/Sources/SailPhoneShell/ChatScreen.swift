import SailAPI
import SailChat
import SailDesign
import SailTouch
import SailWorkbench
import UIKit

/// A chat, pushed over the list it was opened from, its title the chat's own: the conversation as
/// the kit's model has it, the working line under the last row while a turn runs, then what the
/// chat says of itself (reconnecting, ended). It follows the chat while it is on screen and draws
/// what changed once a layout, however many reads came: the rows come and the rows changed since
/// it last drew, never every row, so a long chat draws as a short one does.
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
    private var said: [ChatLine: QuietLine] = [:]
    private var sending: [MessageBubble] = []
    private var stale = true
    private var ticker: Timer?

    /// The chat `line` lists, read through `readers` as `person`.
    public init(_ line: SessionLine, agent: AgentStart, person: String, client: @escaping @MainActor () -> SailClient?, readers: ChatReaders, on device: Device, type: TouchType) {
        self.line = line
        self.readers = readers
        self.type = type
        let conversation = ChatConversation(chat: line.id, place: line.place, agent: agent, client: client)
        conversation.person = { person }
        self.conversation = conversation
        let harness = agent.display
        let views = RowViews(type: type) { [conversation] row in
            switch row.kind {
            case let .request(request) where request.asksOnACard: ChatWords.cardLine(request, harness: harness, person: conversation.person(), on: device)
            case let .failed(failed): ChatLine(words: failed.words, tone: .error)
            case .signedOut: ChatLine(words: ChatWords.signedOut(harness), tone: .secondary)
            default: ChatWords.line(row.kind, harness: harness, person: conversation.person(), on: device) ?? ChatLine(words: "", tone: .tertiary)
            }
        }
        transcript = Transcript(views: views, type: type)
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
        sending = model.pending.enumerated().map { index, words in
            sending.indices.contains(index) && sending[index].words == words ? sending[index] : MessageBubble(words, pending: true, type: type)
        }
        var under = sending as [UIView]
        if let turn {
            working.show(words: turn.words, target: turn.target, time: ChatWords.elapsed(since: turn.since, now: now()))
            under.append(working)
        }
        let lines = foot(model)
        said = said.filter { lines.contains($0.key) }
        under += lines.map { line -> UIView in
            let view = said[line] ?? QuietLine(line, type: type)
            said[line] = view
            return view
        }
        transcript.show(model.rows, changed: model.changed, holding: turn?.row, foot: under)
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
