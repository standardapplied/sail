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
}

private struct Host: View {
    let lines: [ThreadLine]
    let words: Words

    var body: some View {
        // The speaking line is read here, as the screen's inner view reads it, and nowhere else.
        let speaking = ThreadLine(key: .speaking, facts: .message(.speaking(by: "Claude Code", text: words.text, grouped: false)))
        ConversationView(lines: lines, speaking: speaking)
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

        private func settle(_ seconds: Double = 0.6) async {
            try? await Task.sleep(for: .seconds(seconds))
        }

        @Test func aStreamingMessageDrawsItsOwnRowAndNoOtherInADebugBuild() async throws {
            #if DEBUG
            let words = Words()
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
            let controller = UIHostingController(rootView: Host(lines: lines(300), words: words))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            await settle(1.2)
            let drawn = ChatCounters.lineBodies
            #expect(drawn > 0)
            for index in 1 ... 20 {
                words.text += " word\(index)"
                await settle(0.05)
            }
            await settle(0.5)
            let after = ChatCounters.lineBodies - drawn
            // Twenty frames of words: the speaking row each time; a row of the lines above is never drawn again for them.
            #expect(after >= 1)
            #expect(after <= 20 + 2, "\(after) line bodies for 20 frames of words")
            window.isHidden = true
            #endif
        }
    }
}
