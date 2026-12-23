import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

/// What a desk thread's screen says of the quiet checks its routine folds (WIRE.md section 4zh, O1): one line before a wake that
/// carries them (`wire-next/thread-messages-routine-woke-quiet-before`), and one at the tail for those since the newest loud run
/// (`wire-next/routine-desk-thread-quiet-before`), which a `thread.changed` moves with no read of the transcript.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct QuietChecksScreensTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .gmt
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }()

    /// 2026-11-11T11:00:00Z, two hours after the recorded quiet runs began, the same day in London.
    private static let now = Date(timeIntervalSince1970: 1_794_394_800)

    private static func recorded(_ name: String) throws -> [String: Any] {
        let answer = try #require(try Goldens.object("wire-next/\(name).json")["response"] as? [String: Any])
        return try #require(answer["body"] as? [String: Any])
    }

    /// The recorded wake that folds two quiet checks, as message 3 of the recorded thread.
    private static func wake() throws -> [String: Any] {
        var note = try #require((try recorded("thread-messages-routine-woke-quiet-before")["messages"] as? [[String: Any]])?.first)
        note["thread_id"] = threadID
        note["id"] = "\(threadID).3"
        note["seq"] = 3
        return note
    }

    /// The recorded desk's routine with `count` quiet checks folded since its newest loud run, none for nil.
    private static func routine(quiet count: Int?) throws -> [String: Any] {
        var routine = try #require(try recorded("routine-desk-thread-quiet-before")["routine"] as? [String: Any])
        if let count {
            routine["quiet_before"] = ["count": count, "since": "2026-11-11T09:01:05.656Z"]
        } else {
            routine["quiet_before"] = nil
        }
        return routine
    }

    /// The recorded thread as a desk, its routine folding `count` quiet checks.
    private static func desk(quiet count: Int?) throws -> [String: Any] {
        var thread = try #require(try Goldens.object("wire/thread.json")["response"] as? [String: Any])["body"] as? [String: Any] ?? [:]
        thread["routine"] = try routine(quiet: count)
        return thread
    }

    private func openDesk(_ bench: Bench, quiet count: Int?) async throws -> StreamDesk.Opened {
        let stream = try await bench.launch(at: 3)
        let thread = try Self.desk(quiet: count), note = try Self.wake()
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 3) { $0 = thread })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 3) { page in
            page["messages"] = [note] + (page["messages"] as? [[String: Any]] ?? [])
        })
        await bench.until { bench.store.thread != nil }
        return stream
    }

    private func screen(_ bench: Bench) -> ThreadScreen? {
        bench.store.threadScreen(now: Self.now, calendar: Self.calendar)
    }

    @Test func aWakeThatFoldsQuietChecksSaysThemBeforeItsDivider() async throws {
        let bench = Bench()
        _ = try await openDesk(bench, quiet: nil)
        let lines = try #require(screen(bench)?.lines)
        let woke = try #require(lines.first { $0.key == .message("\(threadID).3") })
        #expect(woke.divider?.quiet == "2 quiet checks since 09:01")
        #expect(woke.divider?.words == "Woke on schedule · weekdays 14:00")
        #expect(woke.facts == .message(.line("Woke on schedule, weekdays 14:00")), "the Mac draws its text as before")
        #expect(lines.filter { $0.divider?.quiet != nil }.count == 1, "no other line folds quiet checks")
        #expect(screen(bench)?.quiet == nil, "nothing quiet since the newest loud run")
    }

    @Test func theTailSaysTheQuietChecksSinceTheNewestLoudRunAndMovesWithTheThreadAlone() async throws {
        let bench = Bench()
        let stream = try await openDesk(bench, quiet: 2)
        #expect(screen(bench)?.quiet == "2 quiet checks since 09:01")
        let lines = screen(bench)?.lines, newest = screen(bench)?.newest

        stream.write(try Wire.frame("thread-changed", id: 30) { frame in
            frame["thread_id"] = threadID
            frame["object"] = try? Self.desk(quiet: 3)
        })
        await bench.until { screen(bench)?.quiet == "3 quiet checks since 09:01" }
        #expect(screen(bench)?.lines == lines && screen(bench)?.newest == newest, "the transcript is as it was")

        stream.write(try Wire.frame("thread-changed", id: 31) { frame in
            frame["thread_id"] = threadID
            frame["object"] = try? Self.desk(quiet: nil)
        })
        await bench.until { screen(bench)?.quiet == nil }
        #expect(bench.desk.asked.count == 0, "nothing was read again")
    }
}
