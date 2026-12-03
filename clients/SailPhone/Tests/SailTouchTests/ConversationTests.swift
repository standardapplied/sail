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

    @Test func theTranscriptKeepsARowsViewAndFollowsItsNewestLineUntilThePersonScrollsUp() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let transcript = Transcript(type: type)
        transcript.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
        func row(_ words: String) -> UIView { QuietLine(String(repeating: words + " ", count: 40), .tertiary, type: type) }
        let first = row("one"), second = row("two")
        transcript.show([first, second], gaps: [ConversationMeasure.gap, ConversationMeasure.gap])
        transcript.layoutIfNeeded()
        #expect(transcript.rows.count == 2 && transcript.rows.first === first && transcript.pinned && transcript.jump.isHidden)
        let more = (0 ..< 6).map { row("more \($0)") }
        transcript.show([first, second] + more, gaps: Array(repeating: ConversationMeasure.gap, count: 8))
        transcript.layoutIfNeeded()
        #expect(transcript.rows.first === first && transcript.scroll.contentSize.height > 300 && abs(transcript.scroll.contentOffset.y - transcript.foot) <= 1)
        transcript.scroll.contentOffset = .zero
        #expect(!transcript.pinned && !transcript.jump.isHidden)
        transcript.show([first, second] + more + [row("last")], gaps: Array(repeating: ConversationMeasure.gap, count: 9))
        transcript.layoutIfNeeded()
        #expect(transcript.scroll.contentOffset.y == 0, "it moved under the person: \(transcript.scroll.contentOffset)")
        transcript.jump.sendActions(for: .touchUpInside)
        #expect(transcript.pinned && transcript.jump.isHidden && abs(transcript.scroll.contentOffset.y - transcript.foot) <= 1)
        #expect(transcript.raised.isHidden && transcript.jump.size == .small)
        transcript.show([second], gaps: [ConversationMeasure.gap])
        #expect(transcript.rows.count == 1 && transcript.rows.first === second && first.superview == nil)
    }

    /// A finger on the conversation while a reply streams: a drag too slow to leave the foot is
    /// not pulled back by the next line; lifted away from the foot, it stays there and offers the
    /// way back; lifted at the foot, it follows again.
    @Test func whileAFingerHoldsTheTranscriptAStreamingReplyMovesNothing() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let transcript = Transcript(type: type)
        transcript.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
        func row(_ words: String) -> UIView { QuietLine(String(repeating: words + " ", count: 40), .tertiary, type: type) }
        var rows = (0 ..< 8).map { row("line \($0)") }
        func show() {
            transcript.show(rows, gaps: Array(repeating: ConversationMeasure.gap, count: rows.count))
            transcript.layoutIfNeeded()
        }
        show()
        let scroll = transcript.scroll, held = transcript.foot - Look.Space.s / 2
        transcript.scrollViewWillBeginDragging(scroll)
        scroll.contentOffset.y = held
        #expect(transcript.pinned, "a drag of \(Look.Space.s / 2) pt left the foot")
        rows.append(row("streamed"))
        show()
        #expect(abs(scroll.contentOffset.y - held) <= 1, "the next line pulled the conversation from under the finger: \(scroll.contentOffset.y), held at \(held)")
        transcript.scrollViewDidEndDragging(scroll, willDecelerate: false)
        #expect(!transcript.pinned && !transcript.jump.isHidden && !transcript.raised.isHidden)
        rows.append(row("more"))
        show()
        #expect(abs(scroll.contentOffset.y - held) <= 1, "\(scroll.contentOffset.y), held at \(held)")
        transcript.scrollViewWillBeginDragging(scroll)
        scroll.contentOffset.y = transcript.foot
        transcript.scrollViewDidEndDragging(scroll, willDecelerate: false)
        rows.append(row("last"))
        show()
        #expect(transcript.pinned && transcript.jump.isHidden && abs(scroll.contentOffset.y - transcript.foot) <= 1)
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
