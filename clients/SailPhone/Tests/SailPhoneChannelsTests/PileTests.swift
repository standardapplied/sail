import Foundation
import SailAPI
import SailSession
import SailDesign
import SailPanels
import SwiftUI
import Testing
import UIKit
@testable import SailPhoneChannels
import SailTouchChat
import SailTouchLook

/// The people control in a bar, as it is drawn: one glyph's width and its count's, 44 pt tall, its room before the count is read
/// that of one digit, past 99 no wider; and frames of it at 1, 3, 12, 99 and 128, light and dark, written only where `SAIL_FRAMES`
/// names a folder.
@MainActor
struct PileTests {
    nonisolated private static let folder = ProcessInfo.processInfo.environment["SAIL_FRAMES"]

    private func size(_ count: Int?) -> CGSize {
        UIHostingController(rootView: PeopleCountLabel(people: PeopleCount(count: count))).sizeThatFits(in: CGSize(width: 1_000, height: 1_000))
    }

    @Test func theControlIsAGlyphAndItsCountAndNoWider() {
        let waiting = size(nil)
        #expect(abs(waiting.height - Look.Size.bar) < 0.5, "the button's 44 pt, not \(waiting.height)")
        #expect(abs(waiting.width - size(5).width) < 0.5, "waiting, it holds one digit's room")
        #expect(size(12).width > size(5).width && size(99).width > size(5).width)
        #expect(abs(size(100).width - size(1_100).width) < 0.5, "past 99 the count says the same")
        #expect(size(128).width < Look.Size.bar * 2, "about one glyph's width and its digits, never a pile")
    }

    @Test(.enabled(if: folder != nil)) func framesOfTheControl() throws {
        let folder = try #require(Self.folder)
        for scheme in [ColorScheme.light, .dark] {
            let look = look(for: scheme, contrast: .standard)
            let set = VStack(alignment: .trailing, spacing: Look.Space.l) {
                ForEach([1, 3, 12, 99, 128], id: \.self) { count in
                    HStack(spacing: 0) {
                        PeopleCountLabel(people: PeopleCount(count: count)).padding(.leading, Look.Space.m)
                        Image(systemName: "magnifyingglass").frame(width: Look.Size.bar, height: Look.Size.bar).foregroundStyle(Color(look.text))
                    }
                    .background(Color(look.fillWell), in: Capsule())
                }
            }
            .padding(Look.Space.xl)
            .background(Color(look.surface))
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: set)
            renderer.scale = 3
            let image = try #require(renderer.uiImage)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: "\(folder)/people-count-\(scheme == .light ? "light" : "dark").png"))
        }
    }
}

/// Frames of an agent's row as each sign-in stands: offered, on its way, refused in the server's words; written only where
/// `SAIL_FRAMES` names a folder.
@MainActor
struct SignInRowFramesTests {
    nonisolated private static let folder = ProcessInfo.processInfo.environment["SAIL_FRAMES"]

    @MainActor final class Standing: AgentSignIns {
        let standing: SignInStanding?
        init(_ standing: SignInStanding?) { self.standing = standing }
        func standing(of _: String, in _: String?) -> SignInStanding? { standing }
        func signIn(
            to _: String, named _: String, thread _: String?, host _: SignInHost, still _: @escaping @MainActor () -> Bool, opened _: @escaping @MainActor () -> Void
        ) {}
    }

    @Test(.enabled(if: folder != nil)) func framesOfSignInRows() throws {
        let folder = try #require(Self.folder)
        let states: [SignInStanding?] = [nil, .asking, .open, .refused("Only the thread's owner opens its Terminal and Files."), .unanswered("The server did not answer.")]
        for scheme in [ColorScheme.light, .dark] {
            let look = look(for: scheme, contrast: .standard)
            let rows = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(states.enumerated()), id: \.offset) { _, standing in
                    PeopleRow(face: .agent("Codex", harness: "codex"), name: "Codex", said: PeopleWords.signedOut) {
                        SignInLine(harness: "codex")
                    } offer: {
                        SignInButton(harness: "codex", named: "Codex", still: StillShown())
                    }
                    .environment(\.agentSignIns, Standing(standing))
                }
            }
            .padding(.horizontal, PeopleMeasure.side)
            .frame(width: 390)
            .background(Color(look.surface))
            .environment(\.look, look)
            let renderer = ImageRenderer(content: rows)
            renderer.scale = 3
            let image = try #require(renderer.uiImage)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: "\(folder)/sign-in-rows-\(scheme == .light ? "light" : "dark").png"))
            let words = "Codex is not signed in in Uday's workspace. Uday signs in there in a terminal, and the next message here starts it."
            let notes = VStack(alignment: .leading, spacing: Look.Space.xl) {
                ForEach(Array(states.enumerated()), id: \.offset) { _, standing in
                    ThreadLineView(ThreadLine(key: .message("n"), facts: .message(.line(words)), signIn: "codex")).environment(\.agentSignIns, Standing(standing))
                }
            }
            .padding(Look.Space.l)
            .frame(width: 390)
            .background(Color(look.surface))
            .environment(\.look, look)
            let drawn = ImageRenderer(content: notes)
            drawn.scale = 3
            let noteImage = try #require(drawn.uiImage)
            try #require(noteImage.pngData()).write(to: URL(fileURLWithPath: "\(folder)/sign-in-notes-\(scheme == .light ? "light" : "dark").png"))
        }
    }
}
