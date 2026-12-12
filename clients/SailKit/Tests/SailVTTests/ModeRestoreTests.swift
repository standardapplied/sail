import SailKitTestSupport
import SailVT
import Testing

/// The modes the host restores ahead of a replay (its `TermModes`, `modes/restores.json`) are read
/// on the client's own terminal: a screen fed the restore answers, encodes and pastes as one fed the
/// stream it was made from, and one fed the stream and then what leaves its modes as a fresh one.
@Suite struct ModeRestoreTests {
    private struct Probe: Sendable {
        let name: String
        let read: @Sendable (Screen) throws -> [UInt8]
    }

    private static let probes: [Probe] = {
        let asked = ["\u{1b}[?u", "\u{1b}[?1049l\u{1b}[?u", "\u{1b}[?47h\u{1b}[?u"] + [1, 66, 1004, 1007, 2004, 2031, 2048].map { "\u{1b}[?\($0)$p" }
        let keys = [
            KeyInput(key: .c, modifiers: .control, text: "c", unshifted: "c"), KeyInput(key: .enter, modifiers: .shift),
            KeyInput(key: .arrowUp), KeyInput(key: .numpad1, text: "1", unshifted: "1"),
        ]
        let mouse = [
            MouseInput(action: .press, button: .left, x: 5, y: 5), MouseInput(action: .motion, button: .left, x: 25, y: 25),
            MouseInput(action: .release, button: .left, x: 25, y: 25), MouseInput(action: .motion, button: nil, x: 45, y: 45),
        ]
        return asked.map { query in Probe(name: query.debugDescription) { $0.feed(Array(query.utf8)).reply } }
            + keys.map { key in Probe(name: "\(key.modifiers.rawValue)-\(key.key)") { $0.encode(key) } }
            + mouse.map { event in Probe(name: "\(event.action) \(String(describing: event.button))") { $0.encode(event) } }
            + [
                Probe(name: "paste") { screen in
                    guard case let .send(bytes) = screen.paste("a\nb") else { return [] }
                    return bytes
                },
                Probe(name: "the screen shown") { screen in
                    _ = screen.feed(Array("shown\u{1b}[?47l".utf8))
                    return try screen.text().contains("shown") ? [1] : [0]
                },
            ]
    }()

    @Test func aTerminalFedTheRestoreBehavesAsOneFedTheStream() throws {
        let pairs = try Goldens.restores()
        try #require(pairs.count >= 20)
        for (stream, restore, leave) in pairs {
            for probe in Self.probes {
                #expect(try probe.read(fed(stream)) == probe.read(fed(restore)), "\(stream.debugDescription), \(probe.name)")
                #expect(try probe.read(fed(stream + leave)) == probe.read(fed("")), "\(stream.debugDescription) left, \(probe.name)")
            }
        }
    }

    private func fed(_ bytes: String) throws -> Screen {
        let screen = try Screen(size: GridSize(columns: 80, rows: 24), scrollbackBytes: 1 << 16, palette: .dark)
        _ = screen.feed(Array(bytes.utf8))
        return screen
    }
}
