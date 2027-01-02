import AppKit
import SailControls
import SailLook
import SailPanels
import SailShell
import SwiftUI

/// Tasks' board in a window never ordered in, as AppKit draws it, its scroll views among what is drawn: `ImageRenderer`'s stills
/// hold none, so what a scroll view cuts off a card (its focus ring) shows only here. Both looks, into `tasks/` in the folder.
@MainActor
enum TasksShots {
    private enum Stand: String, CaseIterable {
        /// One card with no state's glyph, no key pressed.
        case unkeyed
        /// The same card clicked, as the board is drawn on the way back from its thread.
        case clicked
        /// The keys on it: first in the first lane.
        case keyed
        /// The keys on the one card of the last lane.
        case keyedLast = "keyed-last"
        /// A lane of cards with a glyph and without, the keys on one without.
        case mixed
        /// A lane taller than the board, the keys walked to its last card.
        case scrolled
    }

    static func run(into folder: URL) async throws {
        let shots = folder.appending(path: "tasks")
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        for stand in Stand.allCases {
            for (lookName, look) in [("light", Look.light), ("dark", Look.dark)] {
                try await write(stand, look: look, to: shots.appending(path: "\(stand.rawValue)-\(lookName).png"))
            }
        }
    }

    private static func tile(_ id: String, _ title: String, _ state: ThreadState = .quiet) -> BoardTileFacts {
        BoardTileFacts(
            id: id, card: BoardCardFacts(title: title, claimant: nil, state: state), offers: [.claim, .drop], channel: BoardTileFacts.Channel(id: "c1", name: "sail")
        )
    }

    private static func lanes(_ lanes: [[BoardTileFacts]]) -> BoardShows {
        .columns(
            zip(["Ready", "In progress", "In review", "Done"], lanes).map { BoardColumnFacts(id: $0, title: $0, tiles: $1) }, failed: nil
        )
    }

    /// The board shows its lanes first, then the keys move, as they do under a person's hand.
    private static func write(_ stand: Stand, look: Look, to url: URL) async throws {
        let model = TasksModel(), chief = tile("chief", "Chief of Staff")
        switch stand {
        case .unkeyed, .clicked, .keyed: model.show(lanes([[chief], [], [], []]))
        case .keyedLast: model.show(lanes([[], [], [], [chief]]))
        case .mixed:
            model.show(lanes([[tile("a", "Ship the onboarding checklist", .working), chief, tile("b", "Write the release notes", .needsYou)], [], [], []]))
        case .scrolled: model.show(lanes([(1 ... 12).map { tile("t\($0)", "Task \($0)") }, [], [], []]))
        }
        let host = NSHostingView(rootView: TasksBoard(model: model).environment(\.look, look))
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 420)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        window.contentView = host
        try await settle(window)
        switch stand {
        case .unkeyed: break
        case .clicked: model.choose("chief")
        case .keyed, .keyedLast: model.walk(.down)
        case .mixed:
            model.walk(.down)
            model.walk(.down)
        case .scrolled:
            for _ in 1 ... 12 {
                model.walk(.down)
                try await settle(window)
            }
        }
        try await settle(window)
        let bitmap = try SettingsShots.drawn(host)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
        print(url.path)
    }

    private static func settle(_ window: NSWindow) async throws {
        for _ in 0 ..< 3 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .seconds(Look.Timing.panel))
        }
    }
}
