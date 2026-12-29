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

/// The agent's words as they arrive: a model of the speaking line the way the screen holds it, read in one view.
@MainActor @Observable
private final class Words {
    var text = "Running"
    /// The conversation said it is open at its end.
    @ObservationIgnored var open = false
}

private struct Host: View {
    let lines: [ThreadLine]
    let words: Words

    var body: some View {
        // The speaking line is read here, as the screen's inner view reads it, and nowhere else.
        let speaking = ThreadLine(key: .speaking, facts: .message(.speaking(by: "Claude Code", text: words.text, grouped: false)))
        ConversationView(lines: lines, speaking: speaking, atEnd: { if $0 { words.open = true } })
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
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
            let controller = UIHostingController(rootView: Host(lines: lines(300), words: words))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            #expect(await Turns.until { words.open && ChatCounters.lineBodies > 0 }, "the conversation never opened at its end")
            // What the first showing still had to draw is drawn with the first words, before anything is counted.
            await say(words.text + " first", on: words)
            await say(words.text + " second", on: words)
            let drawn = ChatCounters.lineBodies
            for index in 1 ... 20 {
                await say(words.text + " word\(index)", on: words)
            }
            let after = ChatCounters.lineBodies - drawn
            // Twenty frames of words: the speaking row each time; a row of the lines above is never drawn again for them.
            #expect(after >= 1)
            #expect(after <= 20 + 2, "\(after) line bodies for 20 frames of words")
            window.isHidden = true
            #endif
        }
    }
}
