import SailChat
import SailDesign
import UIKit

/// The views a conversation's rows are shown in, each form in its own kind of view. A row that
/// changes is shown again in the view it has: a streaming reply keeps its selection and a code
/// block where it was scrolled. A row coming into sight takes a view a row of its kind left
/// behind, or a new one where none is spare; nothing of the row before stays in it. A request
/// that waits for the person is a card, which `card` fills in and answers.
@MainActor
public final class RowViews {
    /// What a row that reads as one quiet line says: a note, a request, the turn's failure, the
    /// harness signed out.
    public typealias Line = @MainActor (ChatModel.Row) -> ChatLine
    /// Shows a request held in its card, and hears what the person does there.
    public typealias Card = @MainActor (ChatModel.Request, ChatCard) -> Void

    /// How many views it made: what holds a long conversation to a screen's worth.
    public private(set) var made = 0
    private var spare: [ObjectIdentifier: [UIView]] = [:]
    private let type: TouchType
    private let line: Line
    /// Set by the screen that answers the cards, once it is made.
    public var card: Card = { _, _ in }
    /// What Try Again on a failed turn's row does, nil while it is not offered there.
    public var retry: @MainActor (ChatModel.Row) -> (@MainActor () -> Void)? = { _ in nil }

    public init(type: TouchType, line: @escaping Line) {
        self.type = type
        self.line = line
    }

    /// The view of `row`: `had`, the view it has, showing it as it is now, where its form is
    /// still that view's; else another, which the caller puts in `had`'s place.
    public func view(of row: ChatModel.Row, in had: UIView? = nil) -> UIView {
        switch row.kind {
        case let .said(words, attachments):
            let bubble = had as? MessageBubble ?? take { MessageBubble(type: type) }
            bubble.show(words, attached: attachments.map(ChatWords.attached))
            return bubble
        case let .text(text):
            let reply = had as? AgentText ?? take { AgentText(type: type) }
            reply.show(text)
            return reply
        case let .tool(tool):
            let call = had as? ToolLine ?? take { ToolLine(type: type) }
            call.show(words: tool.call.words ?? "", target: ChatWords.target(tool.call.detail), outcome: ChatWords.outcome(tool), failed: tool.state == .failed)
            return call
        case let .request(request) where request.asksOnACard:
            let asked = had as? ChatCard ?? take { ChatCard(type: type) }
            card(request, asked)
            return asked
        case .failed:
            let failed = had as? FailedLine ?? take { FailedLine(type: type) }
            failed.show(line(row))
            failed.offer(retry(row))
            return failed
        case .request, .note, .signedOut:
            let quiet = had as? QuietLine ?? take { QuietLine(type: type) }
            quiet.show(line(row))
            return quiet
        }
    }

    /// `view` left sight: the next row of its kind takes it. What the agent said goes with its
    /// row, so a spare view holds no words, no selection and no code block.
    public func give(_ view: UIView) {
        (view as? AgentText)?.show(nil)
        (view as? ChatCard)?.show(nil)
        spare[ObjectIdentifier(Swift.type(of: view)), default: []].append(view)
    }

    /// Whether `view` stays in the page though its row left sight: a message whose menu is up,
    /// which the menu still points at.
    public func keeps(_ view: UIView) -> Bool {
        (view as? MessageBubble)?.menuUp == true
    }

    private func take<Row: UIView>(_ make: () -> Row) -> Row {
        if let had = spare[ObjectIdentifier(Row.self)]?.popLast() as? Row { return had }
        made += 1
        return make()
    }
}

/// A turn that failed: why, in the line's own ink, and under it Try Again while the chat's last
/// turn is the one that failed, which sends the message that began it again.
@MainActor
public final class FailedLine: UIStackView {
    public let again: TouchButton
    private let line: QuietLine
    private var press: (@MainActor () -> Void)?

    public init(type: TouchType) {
        line = QuietLine(type: type)
        again = TouchButton(ChatWords.tryAgain, .secondary, size: .small, type: type)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        axis = .vertical
        alignment = .leading
        spacing = Look.Space.s
        [line, again].forEach(addArrangedSubview)
        again.isHidden = true
        again.addAction(UIAction { [unowned self] _ in press?() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("FailedLine is made in code")
    }

    public var words: String {
        line.text ?? ""
    }

    public func show(_ said: ChatLine) {
        line.show(said)
    }

    /// Try Again does `press`, or is not offered; whether that changed how tall the row is.
    @discardableResult
    public func offer(_ press: (@MainActor () -> Void)?) -> Bool {
        self.press = press
        guard again.isHidden != (press == nil) else { return false }
        again.isHidden = press == nil
        return true
    }
}

/// The agent's text as a row: its blocks, and under them that it was cut for length where it was.
@MainActor
public final class AgentText: UIStackView {
    public let body: MessageBody
    private let type: TouchType

    public init(type: TouchType) {
        self.type = type
        body = MessageBody(type: type)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        axis = .vertical
        spacing = ConversationMeasure.blockGap
        addArrangedSubview(body)
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("AgentText is made in code")
    }

    /// `text` as it is now, the blocks that are as they were kept; nil, nothing.
    public func show(_ text: ChatModel.Text?) {
        body.show(text?.blocks.blocks ?? [])
        arrangedSubviews.dropFirst().forEach { $0.removeFromSuperview() }
        if text?.clipped == true { addArrangedSubview(QuietLine(ChatWords.clipped, .tertiary, type: type)) }
    }
}
