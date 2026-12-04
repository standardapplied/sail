import SailAPI
import SailChat
import SailDesign
import SailTouch
import Testing
import UIKit

/// The conversation's parts on the simulator: each laid out in a column of a phone's width.
@MainActor
@Suite struct ConversationTests {
    static let width = 358.0

    /// `view` laid out `width` wide, as tall as it needs.
    static func laid(_ view: UIView) -> CGSize {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 2000))
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: host.leadingAnchor), view.topAnchor.constraint(equalTo: host.topAnchor), view.widthAnchor.constraint(equalToConstant: width)])
        host.layoutIfNeeded()
        return view.bounds.size
    }

    @Test func aPersonsMessageHugsItsWordsAtTheTrailingSideAndTakesAtMostItsShare() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let short = MessageBubble("hi", type: type), long = MessageBubble(String(repeating: "Which tests cover the berths? ", count: 12), type: type)
        _ = Self.laid(short)
        let tall = Self.laid(long)
        #expect(abs(short.drawn.maxX - Self.width) <= 0.5 && short.drawn.width < Self.width / 2, "\(short.drawn)")
        #expect(long.drawn.width <= Self.width * ConversationMeasure.saidShare + 0.5 && long.drawn.width > Self.width / 2 && tall.height > 2 * short.bounds.height, "\(long.drawn)")
        #expect(long.words.hasPrefix("Which tests") && short.interactions.contains { $0 is UIContextMenuInteraction })
    }

    @Test func theConversationsLinesAreAsTallAsTheirStyleSays() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        func line(_ said: NSAttributedString) throws -> Double {
            let font = try #require(said.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            let lines = try #require(said.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            return lines.lineHeightMultiple * font.lineHeight / font.pointSize
        }
        let body = try line(type.said("a", type.font(.body), { $0.text }, in: TextStyle.body)), code = try line(type.said("a", type.font(.code), { $0.text }, in: TextStyle.code))
        let quiet = try line(try #require(QuietLine("Stopped", .tertiary, type: type).attributedText))
        #expect(abs(body - TextStyle.body.lineHeight / TextStyle.body.size) < 0.001 && abs(code - TextStyle.code.lineHeight / TextStyle.code.size) < 0.001)
        #expect(abs(quiet - TextStyle.small.lineHeight / TextStyle.small.size) < 0.001)
    }

    @Test func aQuietLineSaysItsLeadInItsOwnInk() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let line = QuietLine(ChatLine(words: "Needs you · A request", tone: .secondary, lead: "Needs you", leadTone: .needsYou), type: type)
        let said = try #require(line.attributedText)
        let lead = try #require(said.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor), rest = try #require(said.attribute(.foregroundColor, at: said.length - 1, effectiveRange: nil) as? UIColor)
        #expect(TouchTests.rgba(lead, .light) == TouchTests.rgba(.ink { $0.text }, .light), "what calls the person to act is said in ink: the accent is the mark's")
        #expect(TouchTests.rgba(rest, .dark) == TouchTests.rgba(.ink { $0.textSecondary }, .dark))
        #expect(said.string == "Needs you · A request")
    }

    @Test func whatTheAgentSaysKeepsItsSettledBlocksAsItStreams() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let body = MessageBody([.paragraph("First."), .paragraph("Seco")], type: type)
        let first = try #require(body.arrangedSubviews.first), open = try #require(body.arrangedSubviews.last)
        body.show([.paragraph("First."), .paragraph("Second."), .code(language: "swift", text: "let a = 1")])
        #expect(body.arrangedSubviews.count == 3 && body.arrangedSubviews.first === first && body.arrangedSubviews[1] === open, "the paragraph that grows is made again")
        #expect((body.arrangedSubviews[1] as? MessageWords)?.text == "Second." && body.code.map(\.code) == ["let a = 1"])
        let block = try #require(body.code.first)
        body.show([.paragraph("First."), .paragraph("Second."), .code(language: "swift", text: "let a = 1\nlet b = 2")])
        #expect(body.code.first === block && block.code == "let a = 1\nlet b = 2", "the code block that grows is made again")
        body.show([.paragraph("First."), .paragraph("Second."), .code(language: "sh", text: "ls")])
        #expect(body.code.first !== block && body.code.map(\.language) == ["sh"])
        body.show([.paragraph("First.")])
        #expect(body.arrangedSubviews.count == 1 && body.blocks == [.paragraph("First.")])
    }

    @Test func inlineMarkdownIsSetInTheBodysFacesAndALinkKeepsItsAddress() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let body = MessageBody([.paragraph("plain **strong** `code` [docs](https://example.com/d)")], type: type)
        let said = try #require((body.arrangedSubviews.first as? MessageWords)?.attributedText)
        func attribute(_ key: NSAttributedString.Key, of word: String) -> Any? {
            said.attribute(key, at: (said.string as NSString).range(of: word).location, effectiveRange: nil)
        }
        #expect(said.string == "plain strong code docs")
        #expect(attribute(.font, of: "strong") as? UIFont == type.font(.body.weighted(.semibold)) && attribute(.font, of: "plain") as? UIFont == type.font(.body))
        #expect(attribute(.font, of: "code") as? UIFont == type.font(.code) && attribute(.backgroundColor, of: "code") != nil)
        #expect((attribute(.link, of: "docs") as? URL)?.absoluteString == "https://example.com/d" && attribute(.link, of: "plain") == nil)
    }

    @Test func aCodeBlockNeverWrapsAndCopiesItsCode() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let code = String(repeating: "let berths = harbor.piers.flatMap(\\.berths) ", count: 4) + "\nshort"
        let block = CodeBlock(language: "swift", code: code, type: type)
        _ = Self.laid(block)
        #expect(block.lines.scrolls && block.lines.bounds.width <= Self.width, "\(block.lines.contentSize) in \(block.lines.bounds)")
        let short = CodeBlock(language: "", code: "a", type: type)
        _ = Self.laid(short)
        #expect(!short.lines.scrolls)
        let board = UIPasteboard.withUniqueName()
        block.pasteboard = board
        block.copy.sendActions(for: .touchUpInside)
        #expect(board.string == code)
        #expect(block.copy.kind == .quiet && block.copy.size == .small, "Copy is the quiet button: an underline says a link")
    }

    /// The small button stands in a line of words and still takes a finger: its box is the small
    /// one's, its touches come from a finger's reach above and below it, and an icon widens it.
    @Test func aSmallButtonIsDrawnSmallAndTouchedAsAFingerNeeds() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let plain = TouchButton("Jump to Latest", .secondary, size: .small, type: type), iconed = TouchButton("Jump to Latest", .secondary, size: .small, icon: .down, type: type)
        let row = UIStackView(arrangedSubviews: [plain, iconed])
        row.alignment = .center
        row.spacing = Look.Space.s
        row.translatesAutoresizingMaskIntoConstraints = false
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 600, height: 200))
        host.addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: host.leadingAnchor), row.topAnchor.constraint(equalTo: host.topAnchor)])
        host.layoutIfNeeded()
        #expect(abs(plain.bounds.height - ButtonSize.small.height) <= 0.5 && abs(iconed.bounds.width - plain.bounds.width - ButtonSize.mark - ButtonSize.markGap) <= 0.5, "\(plain.bounds) \(iconed.bounds)")
        let reach = (Look.touchTarget - plain.bounds.height) / 2
        #expect(plain.point(inside: CGPoint(x: plain.bounds.midX, y: -reach + 1), with: nil) && !plain.point(inside: CGPoint(x: plain.bounds.midX, y: -reach - 1), with: nil))
        let usual = TouchButton("Continue", .primary, type: type)
        #expect(usual.size == .touch && usual.intrinsicContentSize.height == Look.touchTarget)
    }

    /// The raised shadow is the look's: a layer for each of its layers, each as soft and as far
    /// down as the look says, round the box that casts it.
    @Test func whatIsRaisedCastsTheLooksShadow() {
        let raised = Raised(radius: ButtonSize.small.radius)
        raised.frame = CGRect(x: 0, y: 0, width: 120, height: 26)
        raised.overrideUserInterfaceStyle = .dark
        raised.updateTraitsIfNeeded()
        raised.layoutIfNeeded()
        let layers = Look.Shadow.raised.layers(.dark)
        #expect(raised.cast.count == layers.count && !raised.isUserInteractionEnabled)
        for (cast, layer) in zip(raised.cast, layers) {
            #expect(Double(cast.shadowOpacity) == Double(Float(layer.color.alpha)) && cast.shadowRadius == layer.blur / 2 && cast.shadowOffset == CGSize(width: 0, height: layer.y) && cast.shadowPath != nil)
        }
    }

    /// A message of the person's and a paragraph of the agent's, as the server writes them.
    static func said(_ words: String) -> [String: Any] {
        ["type": "message", "client_id": UUID().uuidString, "queued": false, "text": words]
    }

    static func reply(_ words: String, more: Bool = false) -> [String: Any] {
        ["type": "text", "clipped": false, "new_paragraph": !more, "text": words]
    }

    /// A call that ran `line` and how it ended.
    static func call(_ id: String, _ line: String, failed: Bool) -> [[String: Any]] {
        let detail: [String: Any] = ["type": "command", "line": line, "background": false, "clipped": false]
        return [["type": "tool", "id": id, "kind": "command", "words": "Run the tests", "clipped": false, "detail": detail], ["type": "tool_done", "id": id, "failed": failed, "output": "exit 1", "clipped": false]]
    }

    /// A chat that reads the server's items as its model does, drawn into a transcript of a
    /// phone's size as the chat's screen draws it: the rows, and those changed since it last drew.
    @MainActor
    final class Chat {
        var model = ChatModel()
        let views: RowViews, transcript: Transcript
        let host: UIWindow
        private var seq: Int64 = 0

        init(height: Double = 700) throws {
            let type = try TouchType(directory: TouchTests.fonts)
            views = RowViews(type: type) { _ in ChatLine(words: "A quiet line", tone: .tertiary) }
            transcript = Transcript(views: views, type: type)
            host = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: height))
            host.addSubview(transcript)
            transcript.fill(host)
        }

        func take(_ items: [[String: Any]]) throws {
            let written = items.map { item -> [String: Any] in
                seq += 1
                return item.merging(["seq": seq, "at": "2026-11-11T09:00:00.656Z"]) { given, _ in given }
            }
            let body = try JSONSerialization.data(withJSONObject: ["items": written, "ended": false])
            model.take(try Endpoint<ChatPage>.chat("chat", after: 0).decode(HTTPResponse(status: 200, body: body)).items, ended: false)
            draw()
        }

        func draw() {
            transcript.show(model.rows, changed: model.changed)
            model.drawn()
            lay()
        }

        /// The layout a display's next frame would make, in the window it fills: there a
        /// paragraph is as tall as its words wrapped.
        func lay() {
            host.layoutIfNeeded()
            transcript.layoutIfNeeded()
        }

        /// The person drags the conversation to `y` and lifts.
        func drag(to y: Double) {
            transcript.scrollViewWillBeginDragging(transcript.scroll)
            transcript.scroll.contentOffset.y = y
            transcript.scrollViewDidEndDragging(transcript.scroll, willDecelerate: false)
            lay()
        }

        /// How far under the top of what is shown row `index` stands.
        func place(of index: Int) -> Double? {
            transcript.view(of: index).map { $0.frame.minY - transcript.scroll.contentOffset.y }
        }

        var atFoot: Bool {
            abs(transcript.scroll.contentOffset.y - transcript.foot) <= 1
        }
    }

    static let paragraph = String(repeating: "Two classes cover the berths. ", count: 6)

    /// Two thousand rows, a message then a reply of five lines, a thousand times.
    static func long() throws -> Chat {
        let chat = try Chat()
        try chat.take((0 ..< 1000).flatMap { [said("Which tests cover berth \($0)?"), reply("Reply \($0). " + String(repeating: "Two classes cover the berths. ", count: 7) + "Both pass.")] })
        return chat
    }

    @Test func theTranscriptFollowsItsNewestLineUntilThePersonScrollsUp() throws {
        let chat = try Chat(height: 300), transcript = chat.transcript
        try chat.take([Self.said("one"), Self.reply(Self.paragraph)])
        let first = try #require(transcript.view(of: 0))
        #expect(transcript.rows.count == 2 && transcript.rows.first === first && first is MessageBubble && transcript.pinned && transcript.jump.isHidden)
        try chat.take((0 ..< 2).flatMap { [Self.said("more \($0)"), Self.reply(Self.paragraph)] })
        #expect(transcript.view(of: 0) === first && transcript.scroll.contentSize.height > 300 && chat.atFoot)
        transcript.scroll.contentOffset = .zero
        chat.lay()
        #expect(!transcript.pinned && !transcript.jump.isHidden)
        try chat.take([Self.said("last")])
        #expect(transcript.scroll.contentOffset.y == 0, "it moved under the person: \(transcript.scroll.contentOffset)")
        transcript.jump.sendActions(for: .touchUpInside)
        #expect(transcript.pinned && transcript.jump.isHidden && chat.atFoot && transcript.view(of: 6) != nil)
        #expect(transcript.raised.isHidden && transcript.jump.size == .small)
        let type = try TouchType(directory: TouchTests.fonts), lines: [UIView] = [QuietLine("Reconnecting", .secondary, type: type), WorkingLine(type: type)]
        transcript.show(chat.model.rows, holding: 6, foot: lines)
        chat.lay()
        let rows = transcript.rows, last = try #require(transcript.view(of: 5))
        #expect(transcript.view(of: 6) == nil && rows.suffix(2).elementsEqual(lines) { $0 === $1 }, "the row the working line speaks for takes no room, and the foot stands under the rows")
        #expect(abs(lines[0].frame.minY - last.frame.maxY - ConversationMeasure.gap) <= 0.5 && abs(lines[1].frame.minY - lines[0].frame.maxY - ConversationMeasure.gap) <= 0.5 && chat.atFoot, "\(lines.map(\.frame)) under \(last.frame)")
        transcript.show(chat.model.rows, foot: [lines[1]])
        chat.lay()
        #expect(lines[0].superview == nil && transcript.rows.last === lines[1] && transcript.view(of: 6) != nil)
    }

    /// A finger on the conversation while a reply streams: a drag too slow to leave the foot is
    /// not pulled back by the next line; lifted away from the foot, it stays there and offers the
    /// way back; lifted at the foot, it follows again.
    @Test func whileAFingerHoldsTheTranscriptAStreamingReplyMovesNothing() throws {
        let chat = try Chat(height: 300), transcript = chat.transcript, scroll = transcript.scroll
        try chat.take((0 ..< 4).flatMap { [Self.said("line \($0)"), Self.reply(Self.paragraph)] })
        let held = transcript.foot - Look.Space.s / 2
        transcript.scrollViewWillBeginDragging(scroll)
        scroll.contentOffset.y = held
        #expect(transcript.pinned, "a drag of \(Look.Space.s / 2) pt left the foot")
        try chat.take([Self.said("streamed")])
        #expect(abs(scroll.contentOffset.y - held) <= 1, "the next line pulled the conversation from under the finger: \(scroll.contentOffset.y), held at \(held)")
        transcript.scrollViewDidEndDragging(scroll, willDecelerate: false)
        #expect(!transcript.pinned && !transcript.jump.isHidden && !transcript.raised.isHidden)
        try chat.take([Self.said("more")])
        #expect(abs(scroll.contentOffset.y - held) <= 1, "\(scroll.contentOffset.y), held at \(held)")
        chat.drag(to: transcript.foot)
        try chat.take([Self.said("last")])
        #expect(transcript.pinned && transcript.jump.isHidden && chat.atFoot)
    }

    /// A chat of two thousand messages opens at its foot with views for a screen's rows and the
    /// screen above, and a word streamed into its last row costs that row alone.
    @Test func aLongChatOpensAndStreamsAtTheCostOfWhatIsInSight() throws {
        let chat = try Self.long(), transcript = chat.transcript, views = chat.views
        let made = views.made, measured = transcript.measured, last = try #require(transcript.view(of: 1999)), foot = transcript.foot
        #expect(chat.model.rows.count == 2000 && made < 40 && transcript.rows.count <= made && measured < 40, "\(made) views made, \(transcript.rows.count) held, \(measured) measured")
        #expect(chat.atFoot && transcript.pinned && last.frame.maxY <= transcript.scroll.contentOffset.y + 700 && last.frame.height > 0, "\(last.frame) at \(transcript.scroll.contentOffset.y)")
        #expect(transcript.view(of: 0) == nil && transcript.view(of: 1000) == nil)
        try chat.take([Self.reply(" " + Self.paragraph, more: true)])
        #expect(views.made == made && transcript.measured == measured + 1 && transcript.shownAgain == 1, "a streamed word made \(views.made - made) views, measured \(transcript.measured - measured) rows and showed \(transcript.shownAgain) again")
        #expect(transcript.view(of: 1999) === last && transcript.foot > foot && chat.atFoot, "the row that grew is followed: \(transcript.scroll.contentOffset.y) of \(transcript.foot)")
        transcript.show(chat.model.rows)
        chat.lay()
        #expect(views.made == made && transcript.measured == measured + 1 && transcript.shownAgain == 1, "a draw with nothing new cost a row")
    }

    /// Scrolled up, the person stays where they read: rows that come at the foot move nothing,
    /// and neither do the rows above, measured for the first time as they come near. The whole
    /// trip to the top is made in the views of a few screens, and the scroll bar keeps its length:
    /// the rows measured on the way are within a tenth of what they were estimated.
    @Test func scrolledUpALongChatStaysWhereThePersonReadsAndReusesItsViews() throws {
        let chat = try Self.long(), transcript = chat.transcript, scroll = transcript.scroll
        let whole = scroll.contentSize.height
        chat.drag(to: whole / 2)
        let read = try #require((0 ..< 2000).first { (chat.place(of: $0) ?? -1) >= 0 }), stood = try #require(chat.place(of: read))
        #expect(!transcript.pinned && !transcript.jump.isHidden)
        try chat.take((0 ..< 25).flatMap { [Self.said("later \($0)"), Self.reply(Self.paragraph)] })
        #expect(abs((chat.place(of: read) ?? -1) - stood) <= 0.5 && chat.model.rows.count == 2050 && transcript.view(of: 2049) == nil, "rows that came at the foot moved the row read from \(stood) to \(chat.place(of: read) ?? -1)")
        chat.drag(to: scroll.contentOffset.y - 300)
        let after = try #require(chat.place(of: read))
        #expect(abs(after - stood - 300) <= 1, "rows measured above moved the row read: it stood at \(stood), was dragged 300 pt down, and stands at \(after)")
        var most = 0
        while scroll.contentOffset.y > 0 {
            chat.drag(to: max(0, scroll.contentOffset.y - 1000))
            most = max(most, transcript.rows.count)
        }
        let length = scroll.contentSize.height / 2050 / (whole / 2000)
        #expect(abs(length - 1) < 0.1, "measured, the conversation is \(length) of its estimate")
        #expect(transcript.view(of: 0) != nil && abs((chat.place(of: 0) ?? -1) - Look.Space.l) <= 0.5 && most < 50 && chat.views.made < 50, "at most \(most) views held, \(chat.views.made) made in all")
        transcript.jump.sendActions(for: .touchUpInside)
        #expect(transcript.pinned && chat.atFoot && transcript.view(of: 2049) != nil && chat.views.made < 50)
    }

    /// A view a row left behind shows the next row only: no words, selection, code block scrolled
    /// sideways or failed ink of the row before.
    @Test func aViewTakenByAnotherRowShowsNothingOfTheRowBefore() throws {
        let chat = try Chat()
        try chat.take([Self.reply("First paragraph.\n\n```swift\n" + String(repeating: "let berths = harbor.piers ", count: 8) + "\n```\n"), Self.said("And the piers?"), Self.reply("Only this.")] + Self.call("a", "./gradlew test", failed: true) + [Self.said("Again")] + Self.call("b", "ls", failed: false))
        let rows = chat.model.rows, views = chat.views
        #expect(rows.map(\.kind.form) == [.text, .said, .text, .tool, .said, .tool])
        let reply = try #require(views.view(of: rows[0]) as? AgentText), words = try #require(reply.body.arrangedSubviews.first as? MessageWords), code = try #require(reply.body.code.first)
        _ = Self.laid(reply)
        words.selectedRange = NSRange(location: 0, length: 5)
        code.lines.contentOffset.x = 40
        let made = views.made
        views.give(reply)
        #expect(reply.body.blocks.isEmpty && reply.body.arrangedSubviews.isEmpty, "a spare view kept the words it showed")
        let next = try #require(views.view(of: rows[2]) as? AgentText)
        #expect(next === reply && views.made == made && next.body.code.isEmpty && next.body.arrangedSubviews.count == 1)
        let only = try #require(next.body.arrangedSubviews.first as? MessageWords)
        #expect(only !== words && only.text == "Only this." && only.selectedRange.length == 0)
        let failed = try #require(views.view(of: rows[3]) as? ToolLine), labels = failed.arrangedSubviews.compactMap { $0 as? UILabel }
        #expect(labels.count == 3 && labels[1].text == "./gradlew test" && TouchTests.rgba(labels[2].textColor, .light) == TouchTests.rgba(.ground { $0.error }, .light))
        views.give(failed)
        #expect(views.view(of: rows[5]) === failed && labels[1].text == "ls" && TouchTests.rgba(labels[2].textColor, .light) == TouchTests.rgba(.ink { $0.textTertiary }, .light), "the failed call's ink stayed")
        let bubble = try #require(views.view(of: rows[1]) as? MessageBubble)
        views.give(bubble)
        #expect(views.view(of: rows[4]) === bubble && bubble.words == "Again")
        let grown = views.view(of: rows[4], in: failed)
        #expect(grown is MessageBubble && grown !== failed, "a row whose form changed kept the view of the form it had")
    }

    /// A table that streams takes its rows in place: where the person scrolled it sideways stays.
    @Test func aTableThatStreamsKeepsWhereItWasScrolled() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let head = "| Pier | Covers | Notes |\n| --- | --- | --- |\n", row = "| Pier Four | every size of berth the harbour lists | \(Self.paragraph) |\n"
        let body = MessageBody(MessageBlocks(head + row).blocks, type: type)
        _ = Self.laid(body)
        let table = try #require(body.arrangedSubviews.first as? MessageTable)
        #expect(table.grid.scrolls && table.table.rows.count == 1)
        table.grid.contentOffset.x = 60
        body.show(MessageBlocks(head + row + row).blocks)
        body.layoutIfNeeded()
        #expect(body.arrangedSubviews.first === table && table.table.rows.count == 2 && table.grid.contentOffset.x == 60, "the table was made again, or scrolled back: \(table.grid.contentOffset)")
    }

    @Test func aToolLineSaysItsWordsWhatItActedOnAndHowItEndedAndTheWorkingLineItsStep() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let line = ToolLine(words: "Run the tests", target: String(repeating: "./gradlew test ", count: 20), outcome: "exit 1", failed: true, type: type)
        let size = Self.laid(line)
        let labels = line.arrangedSubviews.compactMap { $0 as? UILabel }
        #expect(labels.first?.text == "Run the tests" && labels.last?.text == "exit 1" && size.height >= ConversationMeasure.listedRow)
        #expect(labels.allSatisfy { $0.frame.maxX <= Self.width + 0.5 } && labels[1].frame.width < labels[1].intrinsicContentSize.width, "\(labels.map(\.frame))")
        #expect(TouchTests.rgba(labels[2].textColor, .light) == TouchTests.rgba(.ground { $0.error }, .light))
        let working = WorkingLine(type: type)
        working.show(words: "Working", target: "", time: "0:12")
        #expect(working.said == ["Working", "0:12"])
        working.show(words: "Run the tests", target: "./gradlew test", time: "0:13")
        #expect(working.said == ["Run the tests", "./gradlew test", "0:13"])
    }

    @Test func aRowMarksWhatNeedsThePersonAndWhatIsWorkingAndATabsIconIsTintedByTheBar() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let icon = Icon.image(.chatOverTerminal, side: LineIcon.side)
        #expect(icon.size == CGSize(width: LineIcon.side, height: LineIcon.side) && icon.renderingMode == .alwaysTemplate)
        let tabs = TouchBar.tabs([(UIViewController(), "Workspaces", .symbol("shippingbox")), (UIViewController(), "Sessions", .drawn(.chatOverTerminal))])
        let items = try #require(tabs.viewControllers).compactMap { $0.tabBarItem }
        #expect(items.count == 2 && items.first?.image?.isSymbolImage == true && items.last?.image?.size == icon.size && items.last?.image?.isSymbolImage == false)
        let badge = try #require(items.last?.badgeColor)
        #expect(TouchTests.rgba(badge, .light) == TouchTests.rgba(.ground { $0.accent }, .light) && TouchTests.rgba(badge, .dark) == TouchTests.rgba(.ground { $0.accent }, .dark), "what needs the person is counted on the accent, not the error's ground")
        var content = TouchRow.Content(name: "hi")
        content.lead = .needsYou
        let row = TouchRow(content, type: type) {}
        #expect(row.content.lead == .needsYou && row.isEnabled)
        _ = Self.laid(row)
        func marks(_ view: UIView) -> [NeedsYouMark] { view.subviews.flatMap { ($0 as? NeedsYouMark).map { [$0] } ?? marks($0) } }
        let mark = try #require(marks(row).first), square = try #require(mark.square.backgroundColor), ring = try #require(mark.ring.backgroundColor)
        #expect(marks(row).count == 1 && mark.square.bounds.size == CGSize(width: 8, height: 8) && mark.square.layer.cornerRadius == Look.Corner.stateMark && mark.bounds.width == 14)
        for style in [UIUserInterfaceStyle.light, .dark] {
            #expect(TouchTests.rgba(square, style) == TouchTests.rgba(.ground { $0.accent }, style) && TouchTests.rgba(ring, style) == TouchTests.rgba(.ink { $0.textSelection }, style))
        }
        content.lead = .working
        #expect(TouchRow(content, type: type).content.lead == .working)
    }
}
