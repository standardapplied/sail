import SailKitTestSupport
import Foundation
import Observation
import SailAPI
import SailDesign
import SailSession
import SwiftUI
import Testing
import UIKit
@testable import SailTouchChat
import SailTouchLook

/// The agent's words as they arrive: a model of the speaking line the way the screen holds it, read by whoever calls ``line()``.
@MainActor @Observable
private final class Words {
    var text = "Running"
    /// What the conversation last said of whether its end is in sight.
    @ObservationIgnored var open = false
    /// How often the line was read, and the words it last held.
    @ObservationIgnored var reads = 0
    @ObservationIgnored var read = ""

    func line() -> ThreadLine? {
        reads += 1
        read = text
        return text.isEmpty ? nil : ThreadLine(key: .speaking, facts: .message(.speaking(by: "Claude Code", text: text, grouped: false)))
    }
}

private struct Host: View {
    let lines: [ThreadLine]
    let words: Words
    var working: String?
    var opening = ConversationView.Opening.latest

    var body: some View {
        // Nothing here reads the words: the conversation is given the way to, as the screen gives it.
        ConversationView(lines: lines, speaking: words.line, working: working, opening: opening, atEnd: { words.open = $0 })
            .sailLook()
    }
}

extension LineDraws {
    @MainActor
    struct RedrawTests {
        private func lines(_ count: Int) -> [ThreadLine] {
            (1 ... count).map { number in
                ThreadLine(key: .message("m\(number)"), facts: .message(.said(by: .init("Ada"), at: "1 min ago", text: "Line \(number).", grouped: false)))
            }
        }

        private func shown(_ host: Host) -> UIWindow {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
            window.rootViewController = UIHostingController(rootView: host)
            window.makeKeyAndVisible()
            return window
        }

        /// The conversation's scroll view: its list's.
        private func list(in view: UIView) -> UIScrollView? {
            (view as? UICollectionView) ?? view.subviews.lazy.compactMap { list(in: $0) }.first
        }

        /// Whether the newest line's foot is at the foot of what the list shows: at most the list's own margin under the lines is left.
        private func atFoot(_ list: UIScrollView) -> Bool {
            below(list) < Double(Look.Space.m) + 1
        }

        /// How far the list's end is under the foot of what it shows.
        private func below(_ list: UIScrollView) -> Double {
            list.contentSize.height + list.adjustedContentInset.bottom - list.contentOffset.y - list.bounds.height
        }

        /// Sets the words and returns once a line's body was evaluated for them: the speaking row draws every change of them, in the
        /// same pass as any other row the change would draw.
        private func say(_ text: String, on words: Words) async {
            let before = ChatCounters.lineBodies
            words.text = text
            #expect(await Turns.until { ChatCounters.lineBodies > before }, "the words were never drawn")
            await Turns.one()
        }

        @Test func aStreamingMessageDrawsItsOwnRowAndNoOtherInADebugBuild() async throws {
            #if DEBUG
            let words = Words()
            let window = shown(Host(lines: lines(300), words: words))
            #expect(await Turns.until { words.open && ChatCounters.lineBodies > 0 }, "the conversation never opened at its end")
            // What the first showing still had to draw is drawn with the first words, before anything is counted.
            await say(words.text + " first", on: words)
            await say(words.text + " second", on: words)
            let drawn = ChatCounters.lineBodies, built = ChatCounters.conversationBodies
            for index in 1 ... 20 {
                await say(words.text + " word\(index)", on: words)
            }
            // Twenty frames of words: the speaking row each time, and nothing else, neither a row above it nor the conversation.
            let rows = ChatCounters.lineBodies - drawn, conversations = ChatCounters.conversationBodies - built
            #expect(rows == 20, "\(rows) line bodies for 20 frames of words")
            #expect(conversations == 0, "the conversation was built \(conversations) times for 20 frames of words")
            window.isHidden = true
            #endif
        }

        @Test func theEndStaysInViewAsAMessageStartsAndGrows() async throws {
            let words = Words()
            words.text = ""
            let window = shown(Host(lines: lines(300), words: words, working: "Claude Code"))
            #expect(await Turns.until { words.open }, "the conversation never opened at its end")
            let list = try #require(list(in: window))
            let start = list.contentOffset.y
            // The words take the working row's place, and then grow past a screen's height.
            for length in [1, 20, 60] {
                let height = list.contentSize.height
                words.text = Array(repeating: "Another line of the message.", count: length).joined(separator: "\n")
                #expect(await Turns.until { list.contentSize.height > height && atFoot(list) }, "\(below(list)) under the foot at \(length) lines")
            }
            #expect(list.contentOffset.y > start + list.bounds.height)
            #expect(words.open)
            window.isHidden = true
        }

        @Test func aConversationShowsOnlyOnceItStandsAtItsEnd() async throws {
            let words = Words()
            words.text = ""
            let window = shown(Host(lines: lines(300), words: words))
            #expect(await Turns.until { words.open }, "the conversation never opened at its end")
            let list = try #require(list(in: window))
            #expect(atFoot(list), "\(below(list)) under the foot as it first showed")
            window.isHidden = true
        }

        @Test func aConversationThatFitsItsRoomOrHasNoLinesShowsToo() async throws {
            for count in [0, 2] {
                let words = Words()
                words.text = ""
                let window = shown(Host(lines: count == 0 ? [] : lines(count), words: words))
                #expect(await Turns.until { words.open }, "a conversation of \(count) lines never showed")
                window.isHidden = true
            }
        }

        @Test func aConversationReadAboveDoesNotMoveAsAMessageGrows() async throws {
            let words = Words()
            let window = shown(Host(lines: lines(300), words: words, opening: .first))
            #expect(await Turns.until { words.reads > 0 && list(in: window) != nil })
            let list = try #require(list(in: window))
            #expect(await Turns.until { list.contentSize.height > list.bounds.height })
            let top = list.contentOffset.y
            for length in [1, 20, 60] {
                words.text = Array(repeating: "Another line of the message.", count: length).joined(separator: "\n")
                #expect(await Turns.until { words.read == words.text }, "the words were never read")
                await Turns.one()
                #expect(list.contentOffset.y == top)
            }
            #expect(!words.open)
            window.isHidden = true
        }
    }
}
