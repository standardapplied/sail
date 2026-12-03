import SailChat
import SailDesign
import UIKit

/// The views a conversation's rows are shown in, each form in its own kind of view. A row that
/// changes is shown again in the view it has: a streaming reply keeps its selection and a code
/// block where it was scrolled. A row coming into sight takes a view a row of its kind left
/// behind, or a new one where none is spare; nothing of the row before stays in it.
@MainActor
public final class RowViews {
    /// What a row that reads as one quiet line says: a note, a request, the turn's failure, the
    /// harness signed out.
    public typealias Line = @MainActor (ChatModel.Row) -> ChatLine

    /// How many views it made: what holds a long conversation to a screen's worth.
    public private(set) var made = 0
    private var spare: [ObjectIdentifier: [UIView]] = [:]
    private let type: TouchType
    private let line: Line

    public init(type: TouchType, line: @escaping Line) {
        self.type = type
        self.line = line
    }

    /// The view of `row`: `had`, the view it has, showing it as it is now, where its form is
    /// still that view's; else another, which the caller puts in `had`'s place.
    public func view(of row: ChatModel.Row, in had: UIView? = nil) -> UIView {
        switch row.kind {
        case let .said(words):
            let bubble = had as? MessageBubble ?? take { MessageBubble(type: type) }
            bubble.show(words)
            return bubble
        case let .text(text):
            let reply = had as? AgentText ?? take { AgentText(type: type) }
            reply.show(text)
            return reply
        case let .tool(tool):
            let call = had as? ToolLine ?? take { ToolLine(type: type) }
            call.show(words: tool.call.words, target: ChatWords.target(tool.call.detail), outcome: ChatWords.outcome(tool), failed: tool.state == .failed)
            return call
        case .request, .note, .failed, .signedOut:
            let quiet = had as? QuietLine ?? take { QuietLine(type: type) }
            quiet.show(line(row))
            return quiet
        }
    }

    /// `view` left sight: the next row of its kind takes it. What the agent said goes with its
    /// row, so a spare view holds no words, no selection and no code block.
    public func give(_ view: UIView) {
        (view as? AgentText)?.show(nil)
        spare[ObjectIdentifier(Swift.type(of: view)), default: []].append(view)
    }

    private func take<Row: UIView>(_ make: () -> Row) -> Row {
        if let had = spare[ObjectIdentifier(Row.self)]?.popLast() as? Row { return had }
        made += 1
        return make()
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
