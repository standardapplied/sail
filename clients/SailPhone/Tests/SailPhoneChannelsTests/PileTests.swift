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

/// The pile in a bar, as it is drawn: as wide as its faces and its count and no wider, in a channel's bar and in a thread's beside
/// More, its room before its members are read that of a full pile with one digit; and frames of it at 1, 2, 3, 12 and 128 members, light and dark, written
/// only where `SAIL_FRAMES` names a folder.
@MainActor
struct PileTests {
    nonisolated private static let folder = ProcessInfo.processInfo.environment["SAIL_FRAMES"]

    private static let faces: [PeopleRoster.Face] = [.person("Uday Chandra"), .agent("Antigravity CLI", harness: "antigravity"), .companyAgent("Chief of Staff")]

    private func size(_ pile: PeoplePile, roomy: Bool = true) -> CGSize {
        UIHostingController(rootView: PeoplePileLabel(pile: pile, roomy: roomy)).sizeThatFits(in: CGSize(width: 1_000, height: 1_000))
    }

    private static func pile(_ count: Int, shown: Int = PeoplePile.shown) -> PeoplePile {
        PeoplePile(faces: Array(faces.prefix(min(count, shown))), count: count, shown: shown)
    }

    @Test func aPileIsAsWideAsWhatItDrawsAndNoWider() {
        let waiting = size(.waiting())
        #expect(abs(waiting.height - Look.Size.bar) < 0.5, "the button’s 44 pt, not \(waiting.height)")
        let one = size(Self.pile(1)).width, two = size(Self.pile(2)).width, three = size(Self.pile(3)).width
        #expect(abs((two - one) - PileMeasure.step) < 0.5 && abs((three - two) - PileMeasure.step) < 0.5, "each face adds its step, and no room is kept for one that is not there")
        #expect(size(Self.pile(12)).width > three && size(Self.pile(128)).width > size(Self.pile(12)).width, "a longer count is wider by its digits alone")
        #expect(abs(size(Self.pile(100)).width - size(Self.pile(1_100)).width) < 0.5, "past 99 the count says the same")
        #expect(abs(waiting.width - three) < 0.5, "waiting, it holds three faces and a digit, a small company's own width")
    }

    @Test func aThreadsPileBesideMoreIsAsWideAsItsFacesToo() {
        let waiting = size(.waiting(shown: 2), roomy: false)
        #expect(abs(size(Self.pile(2, shown: 2), roomy: false).width - waiting.width) < 0.5, "two faces and a digit, as it waited")
        #expect(abs(waiting.width - size(Self.pile(1, shown: 2), roomy: false).width - PileMeasure.step) < 0.5, "one face is a step narrower")
        #expect(waiting.width < size(.waiting()).width, "two faces and no side room, beside More")
    }

    @Test(.enabled(if: folder != nil)) func framesOfThePile() throws {
        let folder = try #require(Self.folder)
        for scheme in [ColorScheme.light, .dark] {
            let look = look(for: scheme, contrast: .standard)
            let set = VStack(alignment: .trailing, spacing: Look.Space.l) {
                ForEach([1, 3, 12, 99, 128], id: \.self) { count in
                    HStack(spacing: Look.Space.l) {
                        Text("\(count)").font(.caption).foregroundStyle(Color(look.textTertiary))
                        PeoplePileLabel(pile: Self.pile(count)).padding(.horizontal, Look.Space.xs).background(Color(look.fillWell), in: Capsule())
                        HStack(spacing: 0) {
                            PeoplePileLabel(pile: Self.pile(count, shown: 2), roomy: false).padding(.leading, Look.Space.m)
                            Image(systemName: "ellipsis").frame(width: Look.Size.bar, height: Look.Size.bar).foregroundStyle(Color(look.text))
                        }
                        .background(Color(look.fillWell), in: Capsule())
                    }
                }
            }
            .padding(Look.Space.xl)
            .background(Color(look.surface))
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: set)
            renderer.scale = 3
            let image = try #require(renderer.uiImage)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: "\(folder)/pile-\(scheme == .light ? "light" : "dark").png"))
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
