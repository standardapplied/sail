import Foundation
import SailDesign
import SailPanels
import SailSession
import SwiftUI
import Testing
import UIKit
@testable import SailTouchChat
import SailTouchLook

extension LineDraws {
    /// The button at a row's end (Add, Resume, Try again, Ask again, Sign in): drawn compact and pressed in the 44 pt a finger needs; and
    /// Sign in, under the note that the person's sign-in ended and at an agent's row, saying where the sign-in stands, its terminal on its
    /// way, refused in the server's words, or not answered, each by harness.
    @MainActor
    struct RowButtonTests {
        private func size(_ view: some View) -> CGSize {
            UIHostingController(rootView: view.environment(\.look, look(for: .light, contrast: .standard))).sizeThatFits(in: CGSize(width: 1_000, height: 1_000))
        }

        @Test func itIsDrawnAsARegularControlAndPressedInTheBarsHeight() {
            #expect(RowButtonMeasure.height == Look.Size.controlRegular && RowButtonMeasure.touch == 44)
            #expect(RowButtonMeasure.height + 2 * RowButtonMeasure.inset == RowButtonMeasure.touch)
            for words in ["Add", "Resume", "Try again", "Ask again", SignInWords.signIn] {
                let fits = size(RowButton(words) {})
                #expect(abs(fits.height - RowButtonMeasure.touch) < 0.5, "\(words): 44 pt tall to the finger, not \(fits.height)")
                #expect(fits.width >= RowButtonMeasure.touch, "\(words): 44 pt wide at least")
            }
            #expect(abs(size(RowButton("Add", busy: true) {}).height - RowButtonMeasure.touch) < 0.5, "busy, the same size")
        }

        /// At the largest Dynamic Type its edge grows with its words, never under them, and it is pressed in more than 44 pt then.
        @Test func atTheLargestTypeItsEdgeGrowsWithItsWords() {
            let regular = size(RowButton("Try again") {})
            let large = size(RowButton("Try again") {}.environment(\.dynamicTypeSize, .accessibility5))
            #expect(large.height > regular.height + Look.Space.l, "taller with its words: \(large.height)")
            #expect(large.width > regular.width)
        }

        @Test func aSignInSaysWhyOnlyOnceItDidNotOpenAndItsWordInProgressToVoiceOver() {
            #expect(SignInStanding.asking.why == nil && SignInStanding.open.why == nil)
            #expect(SignInStanding.refused("Only the thread's owner opens its Terminal and Files.").why == "Only the thread's owner opens its Terminal and Files.")
            #expect(SignInStanding.unanswered("The server did not answer.").why == "The server did not answer.")
            #expect(SignInWords.terminal("Claude Code") == "Sign in to Claude Code")
            #expect(SignInWords.spoken("Codex", standing: nil) == "Sign in to Codex")
            #expect(SignInWords.spoken("Codex", standing: .refused("No.")) == "Try again, Sign in to Codex")
            #expect(SignInWords.spoken("Codex", standing: .asking) == "Signing in to Codex", "busy, the word in progress")
            #expect(SignInWords.spoken("Codex", standing: .open) == "Open the sign-in to Codex")
            #expect([nil, .asking, .open, .refused("No."), .unanswered("No.")].map(SignInWords.button) == ["Sign in", "Sign in", "Open", "Try again", "Try again"])
        }

        /// The note in a thread of the person's own offers Sign in under the server's words; elsewhere the note is the note alone.
        @Test func theNoteOffersSignInOnlyWhereTheLineSaysTheOwnerMayMendIt() {
            let words = "Claude Code is not signed in in Sam's workspace. Sam signs in there in a terminal, and the next message here starts it."
            let doors = Doors()
            func height(_ signIn: String?) -> Double {
                size(ThreadLineView(ThreadLine(key: .message("n"), facts: .message(.line(words)), signIn: signIn)).frame(width: 390).environment(\.agentSignIns, doors)).height
            }
            #expect(height("claude-code") > height(nil) + RowButtonMeasure.height, "the button stands under the note")
            doors.standings[DoorsKey(harness: "claude-code", thread: nil)] = .refused("Only the thread's owner opens its Terminal and Files.")
            #expect(height("claude-code") > height(nil) + RowButtonMeasure.height + 10, "and why it did not open, under that")
            let alone = size(ThreadLineView(ThreadLine(key: .message("n"), facts: .message(.line(words)), signIn: "claude-code")).frame(width: 390)).height
            #expect(abs(alone - height(nil)) < 0.5, "an app that offers no sign-in draws the note alone: \(alone), \(height(nil))")
        }
    }
}

/// Sign-ins a test answers: where each stands is the test's, and every one asked is kept.
@MainActor
final class Doors: AgentSignIns {
    var standings: [DoorsKey: SignInStanding] = [:]
    var asked: [(harness: String, thread: String?)] = []

    func standing(of harness: String, in thread: String?) -> SignInStanding? {
        standings[DoorsKey(harness: harness, thread: thread)]
    }

    func signIn(
        to harness: String, named _: String, thread: String?, host _: SignInHost, still _: @escaping @MainActor () -> Bool, opened _: @escaping @MainActor () -> Void
    ) {
        asked.append((harness, thread))
    }
}

struct DoorsKey: Hashable {
    let harness: String
    let thread: String?
}
