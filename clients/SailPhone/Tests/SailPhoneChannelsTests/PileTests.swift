import Foundation
import SailAPI
import SailSession
import SailDesign
import SwiftUI
import Testing
import UIKit
@testable import SailPhoneChannels
import SailTouchChat
import SailTouchLook

/// The pile in a bar, as it is drawn: the same room before its members are read as after, for any count to 99 ("99+" past it at
/// most), in a channel's bar and in a thread's beside More; and frames of it at 1, 2, 3, 12 and 128 members, light and dark, written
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

    @Test func aChannelsPileHoldsItsRoomFromTheFirstFrameToNinetyNine() {
        let waiting = size(.waiting())
        #expect(abs(waiting.height - Look.Size.bar) < 0.5, "the button’s 44 pt, not \(waiting.height)")
        for count in [1, 2, 3, 12, 99] {
            #expect(abs(size(Self.pile(count)).width - waiting.width) < 0.5, "\(count) members: nothing in the bar moves as they arrive")
        }
        #expect(size(Self.pile(128)).width >= waiting.width && size(Self.pile(128)).width <= waiting.width + Look.Space.l, "99+ at most a little wider")
        #expect(abs(size(Self.pile(128)).width - size(Self.pile(1_100)).width) < 0.5, "bounded past 99")
    }

    @Test func aThreadsPileBesideMoreHoldsItsRoomToo() {
        let waiting = size(.waiting(shown: 2), roomy: false)
        for count in [1, 2, 3, 12, 99] {
            #expect(abs(size(Self.pile(count, shown: 2), roomy: false).width - waiting.width) < 0.5, "\(count) members")
        }
        #expect(waiting.width < size(.waiting()).width, "two faces and no side room, beside More")
    }

    @Test(.enabled(if: folder != nil)) func framesOfThePile() throws {
        let folder = try #require(Self.folder)
        for scheme in [ColorScheme.light, .dark] {
            let look = look(for: scheme, contrast: .standard)
            let set = VStack(alignment: .trailing, spacing: Look.Space.l) {
                ForEach([1, 2, 3, 12, 128], id: \.self) { count in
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
        func standing(of _: String) -> SignInStanding? { standing }
        func signIn(to _: String, named _: String, thread _: String?, opened _: @escaping @MainActor () -> Void) {}
    }

    @Test(.enabled(if: folder != nil)) func framesOfSignInRows() throws {
        let folder = try #require(Self.folder)
        let states: [SignInStanding?] = [nil, .asking, .refused("Only the thread's owner opens its Terminal and Files."), .unanswered("The server did not answer.")]
        for scheme in [ColorScheme.light, .dark] {
            let look = look(for: scheme, contrast: .standard)
            let rows = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(states.enumerated()), id: \.offset) { _, standing in
                    PeopleRow(face: .agent("Codex", harness: "codex"), name: "Codex", said: PeopleWords.signedOut) {
                        SignInWhy(harness: "codex")
                    } offer: {
                        SignInButton(harness: "codex", named: "Codex")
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
