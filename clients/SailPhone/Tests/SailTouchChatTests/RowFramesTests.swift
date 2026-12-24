import Foundation
import SailAPI
import SailDesign
import SailSession
import SwiftUI
import Testing
import UIKit
@testable import SailTouchChat
import SailTouchLook

extension LineDraws {
    /// Frames of a thread's rows in states the demo app opens in none of (an agent's work folded and open), drawn in the simulator as
    /// the rows draw them (the list itself is a collection view no image renderer draws), light and dark. Written only where
    /// `SAIL_FRAMES` names a folder (`TEST_RUNNER_SAIL_FRAMES` to xcodebuild); drawing counts line bodies, so run it apart from
    /// `RedrawTests` (`-only-testing:SailTouchChatTests/RowFramesTests`).
    @MainActor
    struct RowFramesTests {
        nonisolated private static let folder = ProcessInfo.processInfo.environment["SAIL_FRAMES"]

        private func lines(open: Bool) -> [ThreadLine] {
            let steps: [MessageFacts.Step] = ["TerminalHeader.swift", "TerminalHeaderTests.swift", "SplitCommands.swift", "DESIGN-SYSTEM.md", "Symbols.swift"]
                .map { MessageFacts.Step("Read", target: $0) } + [
                    MessageFacts.Step("Ran the terminal suites", target: "swift test --filter Terminal", meta: "Failed", failed: true),
                    MessageFacts.Step("Ran them again", target: "swift test --filter Terminal"),
                ]
            return [
                ThreadLine(key: .message("1"), facts: .message(.said(by: .init("Uday"), at: "14 min", text: "Add Split right, Split down and Close to the terminal header.", grouped: false)), day: Calendar.current.startOfDay(for: .now)),
                ThreadLine(key: .message("2"), facts: .message(.said(by: .init("Claude Code", agent: true), at: "12 min", text: "The header has the three icons now. I split the proof and the spec into two sub-threads.", grouped: false))),
                ThreadLine(key: .message("3"), facts: .message(.steps(.init(count: 7, worked: 190, open: open, lines: open ? steps : [])))),
                ThreadLine(key: .spawned("4"), facts: .spawned(SpawnFacts(rows: [
                    .init(id: "c1", title: "Drive steps", status: Status(.working, said: "Working"), agent: ProgramMark(.claudeCode, said: "Claude Code"), said: "Working · 6 min", span: "6 min"),
                    .init(id: "c2", title: "Update the design spec", status: Status(.done, said: "Done"), agent: ProgramMark(.codex, said: "Codex"), said: "Done"),
                ], running: 1))),
            ]
        }

        @Test(.enabled(if: folder != nil)) func foldedAndOpenWork() throws {
            let folder = try #require(Self.folder)
            for (open, name) in [(false, "steps-folded"), (true, "steps-open")] {
                for scheme in [ColorScheme.light, .dark] {
                    let renderer = ImageRenderer(content: Rows(lines: lines(open: open)).environment(\.look, look(for: scheme, contrast: .standard)))
                    renderer.scale = 3
                    renderer.proposedSize = ProposedViewSize(width: 390, height: nil)
                    let image = try #require(renderer.uiImage)
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(scheme == .light ? "light" : "dark").png"))
                }
            }
        }
    }
}

/// The lines as the conversation stands them, each its gap under the one before and a day's name over the first of its day, on the
/// conversation's ground: what the list draws, without the list, which an image renderer cannot draw.
private struct Rows: View {
    let lines: [ThreadLine]
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(lines, id: \.key) { line in
                let view = ThreadLineView(line)
                if let day = line.day, !view.saysDay {
                    DateSeparator(ThreadWords.day(day, now: .now, calendar: .current))
                        .padding(.top, ConversationMeasure.gap)
                        .padding(.bottom, Look.Space.l)
                }
                view.padding(.top, line.day == nil ? view.above : 0)
            }
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.bottom, Look.Space.xl)
        .frame(width: 390, alignment: .topLeading)
        .background(Color(look.surface))
    }
}
