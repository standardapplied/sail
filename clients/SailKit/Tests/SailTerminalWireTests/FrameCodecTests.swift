import SailAPI
import SailKitTestSupport
import SailTerminalWire
import Testing

@Suite struct FrameCodecTests {
    @Test func everyFrameTheHostWritesDecodesAsItsTypeAndEncodesToTheSameBytes() throws {
        let frames = try Goldens.frames()
        #expect(frames.count == 67)
        for (name, wire) in frames {
            let frame = try FrameCodec.decode(payload: wire.dropFirst(4))
            #expect(messageName(of: frame) == name)
            #expect(try FrameCodec.encode(frame) == wire, "\(name)")
        }
    }

    /// Fields are only appended: every frame as a host from before resuming wrote it (the goldens as they stood before Attach gained
    /// `shown` and `resumeFrom`, and ReplayBegin `resumed` and `offset`) decodes as its type, a field it never wrote read as its
    /// default: shown, the whole replay asked; a replay not resumed, at no known point.
    @Test func everyFrameOfAHostFromBeforeResumingDecodesItsAbsentFieldsAsTheirDefaults() throws {
        let frames = try Goldens.frames("frames-legacy/before-resume.json")
        #expect(frames.count == 64)
        var decoded: [String: Frame] = [:]
        for (name, wire) in frames {
            let frame = try FrameCodec.decode(payload: wire.dropFirst(4))
            #expect(messageName(of: frame) == name)
            decoded[name] = frame
        }
        #expect(decoded["Attach"] == .attach(session: "lounge", write: true, client: "pane-7f", takes: false, shown: true, resumeFrom: Frame.noResume, reads: []))
        #expect(decoded["ReplayBegin"] == .replayBegin(safe: true, resumed: false, offset: Frame.noResume))
        let attach = try #require(frames.first { $0.name == "Attach" }).wire
        #expect(try FrameCodec.decode(payload: attach.dropFirst(4) + [0]) == .attach(session: "lounge", write: true, client: "pane-7f", takes: false, shown: false, resumeFrom: Frame.noResume, reads: []), "an Attach with shown alone")
    }

    /// Fields are only appended: every frame as a host from before `Attach.reads` wrote it decodes as
    /// its type with absent `reads` defaulting to `[]`, and `Attach` carrying `reads: [Frame.readCwd]`
    /// round-trips cleanly.
    @Test func everyFrameOfAHostFromBeforeReadsDecodesItsAbsentReadsAsEmpty() throws {
        let frames = try Goldens.frames("frames-legacy/before-reads.json")
        #expect(frames.count == 66)
        var byName: [String: Frame] = [:]
        for (name, wire) in frames {
            let frame = try FrameCodec.decode(payload: wire.dropFirst(4))
            #expect(messageName(of: frame) == name)
            byName[name] = frame
        }
        #expect(byName["Attach"] == .attach(session: "lounge", write: true, client: "pane-7f", takes: false, shown: false, resumeFrom: 4096, reads: []))
        let withCwd = Frame.attach(session: "lounge", write: true, client: "pane-7f", takes: false, shown: true, resumeFrom: 4096, reads: [Frame.readCwd])
        #expect(try decoded(try FrameCodec.encode(withCwd)) == withCwd)
        let withNone = Frame.attach(session: "lounge", write: true, client: "pane-7f", takes: false, shown: true, resumeFrom: 4096, reads: [])
        #expect(try decoded(try FrameCodec.encode(withNone)) == withNone)
    }

    /// `Welcome.reads` (M7): a host says what it reads after its boot id, and the frame encodes to the bytes the host wrote. A
    /// host from before it writes none, which reads as nothing and is written as that host writes it, with no list. Bytes after
    /// the last field this client knows are a later host's, and are ignored.
    @Test func aWelcomeSaysWhatTheHostReadsAndAnOlderOneSaysNothing() throws {
        let frames = try Goldens.frames("frames-next/welcome-reads.json")
        #expect(frames.map(\.name) == ["Welcome"])
        let wire = try #require(frames.first).wire
        let said = Frame.welcome(hostBootID: "boot-7", reads: ["presence", "resume", "attach_reads", "resize_mark", "ignore_unknown"])
        #expect(try decoded(wire) == said)
        #expect(try FrameCodec.encode(said) == wire)
        #expect(Frame.hostReadsPresence == "presence")
        let baseline = try golden("Welcome")
        #expect(try decoded(baseline) == .welcome(hostBootID: "boot-7", reads: []))
        #expect(try FrameCodec.encode(.welcome(hostBootID: "boot-7")) == baseline)
        #expect(try FrameCodec.decode(payload: wire.dropFirst(4) + [0, 0, 0, 0]) == said, "a field appended after reads was not ignored")
    }

    /// Fields are only appended: every frame as a host from before `Program` wrote it decodes as
    /// its type with absent trailing `program` defaulting to `.none`, and `Attach` carrying
    /// `[Frame.readCwd, Frame.readProgram]` round-trips cleanly.
    @Test func everyFrameOfAHostFromBeforeProgramDecodesItsAbsentProgramAsNone() throws {
        let frames = try Goldens.frames("frames-legacy/before-program.json")
        #expect(frames.count == 66)
        var byName: [String: Frame] = [:]
        for (name, wire) in frames {
            let frame = try FrameCodec.decode(payload: wire.dropFirst(4))
            #expect(messageName(of: frame) == name)
            byName[name] = frame
        }
        var loungeBeforeProgram = lounge
        loungeBeforeProgram.program = .none
        #expect(byName["SessionInfo"] == .sessionInfo(loungeBeforeProgram))
        #expect(byName["Sessions"] == .sessions(SessionPage(sessions: [loungeBeforeProgram, shell], next: "shell")))
        let withProgram = Frame.attach(
            session: "lounge", write: true, client: "pane-7f", takes: false, shown: true, resumeFrom: 4096,
            reads: [Frame.readCwd, Frame.readProgram]
        )
        #expect(try decoded(try FrameCodec.encode(withProgram)) == withProgram)
    }

    /// A session of a harness's own sign-in says so as the host reads it: the agent's fourth field,
    /// after whether it signs in inside, as the golden's agent carries it false.
    @Test func aSignInSessionCarriesItsSignInAfterItsInside() throws {
        let create = Frame.create(SessionCreate(
            session: "app-1", command: [], workingDirectory: "", project: "harbor", room: "",
            size: TerminalSize(columns: 80, rows: 12), workspace: "dock", agent: .signIn("claude-code")
        ))
        let wire = try FrameCodec.encode(create)
        #expect(try decoded(wire) == create)
        #expect(Array(wire.suffix(2)) == [1, 1], "inside, then the sign-in, end the frame")
        #expect(SessionAgent.signIn("claude-code") == SessionAgent(harness: "claude-code", mode: "", inside: true, signIn: true))
        #expect(SessionAgent(harness: "claude-code", mode: "", signIn: true).inside, "a sign-in handed a login was made")
    }

    @Test func theGoldenFramesCarryTheirFieldsInOrder() throws {
        let frames = try Dictionary(uniqueKeysWithValues: Goldens.frames().map { ($0.name, try decoded($0.wire)) })
        #expect(frames["Create"] == .create(SessionCreate(
            session: "lounge", command: [], workingDirectory: "/home/dev", project: "harbor",
            room: "harbor-design", size: TerminalSize(columns: 132, rows: 43), workspace: "dock",
            agent: SessionAgent(harness: "codex", mode: "full-access", inside: true)
        )))
        #expect(frames["Attach"] == .attach(session: "lounge", write: true, client: "pane-7f", takes: false, shown: false, resumeFrom: 4096, reads: [Frame.readCwd]))
        #expect(frames["Presence"] == .presence(shown: false))
        #expect(frames["WriterChanged"] == .writerChanged(fde: "uday", yours: true))
        #expect(frames["Yield"] == .yield(session: "lounge", reason: "a dispatch took the repos", record: "A dispatch took the repos."))
        #expect(frames["Input"] == .input(sequence: 42, bytes: Array("ls -la\r".utf8)))
        #expect(frames["Output"] == .output(lastInputSequence: 42, bytes: Array("héllo ✅\u{1b}[0m\r\n".utf8)))
        #expect(frames["Resize"] == .resize(TerminalSize(columns: 100, rows: 30)))
        #expect(frames["ReplayBegin"] == .replayBegin(safe: true, resumed: true, offset: 4096))
        #expect(frames["Cwd"] == .cwd("/home/dev/workspace/app"))
        #expect(frames["Program"] == .program(argv0: "node", argv1: "codex"))
        #expect(frames["ListSessions"] == .listSessions(after: "", limit: 16))
        #expect(frames["Sessions"] == .sessions(SessionPage(sessions: [lounge, shell], next: "shell")))
        #expect(frames["SessionInfo"] == .sessionInfo(lounge))
        #expect(frames["IssueTicket"] == .issueTicket(
            action: .known(.open), target: "harbor", credential: "sail_uday", workspace: "dock"
        ))
        #expect(frames["Ticket"] == .ticket("tkt_harbor"))
        let chunk = (0 ..< 64 * 1024).map { UInt8(truncatingIfNeeded: $0) }
        #expect(frames["PutChunk"] == .putChunk(id: 7, offset: .max, bytes: chunk))
        if case let .putEnd(id, sha256) = frames["PutEnd"] {
            #expect(id == 7 && sha256.count == 32)
        } else {
            Issue.record("PutEnd is \(String(describing: frames["PutEnd"]))")
        }
        #expect(frames["PutCancel"] == .putCancel(id: .max))
        #expect(frames["PutAck"] == .putAck(id: 7, received: 65536))
        #expect(frames["TicketRefused"] == .ticketRefused(kind: .known(.notFound), reason: "Project 'harbor' is not in the catalog.", remedy: [
            .words("Run '"),
            .command(run: .known(.sail), verb: "sync", args: []),
            .words("'."),
        ]))
        #expect(frames["YieldWorkspace"] == .yieldWorkspace(
            project: "harbor", workspace: "dock",
            reason: "Workspace dock of harbor is being stopped by ana, which ends this terminal.",
            record: "Workspace dock of harbor was stopped by ana."
        ))
        #expect(frames["FilesList"] == .filesList(id: 1, path: "/home/dev/workspace"))
        #expect(frames["FilesStat"] == .filesStat(id: 2, path: "/home/dev/workspace/App.java"))
        #expect(frames["FilesRead"] == .filesRead(id: 3, path: "/home/dev/workspace/App.java", offset: 65536, length: 262_144))
        #expect(frames["FilesCancel"] == .filesCancel(id: 3))
        #expect(frames["FilesWatch"] == .filesWatch([
            WatchedPath(path: "/home/dev/workspace", version: "51:9:4096:1.5:1.5"),
            WatchedPath(path: "/home/dev/workspace/gone.md", version: ""),
        ]))
        #expect(frames["FilesListing"] == .filesListing(FileListing(
            id: 1, version: "51:9:4096:1795210162.152082747:1795210162.152082747",
            entries: [
                FileEntry(name: "App.java", kind: .known(.file), target: .known(.none), size: 12, mtimeNanos: 1_795_210_162_152_082_747, mode: 0o644),
                FileEntry(name: "src", kind: .known(.link), target: .known(.folder), size: 3, mtimeNanos: -1, mode: 0o777),
                FileEntry(name: FileName([0x62, 0x61, 0x64, 0xFF, 0x6E]), kind: .known(.file), target: .known(.none), size: 4, mtimeNanos: 7, mode: 0o600),
            ],
            more: false, truncated: true
        )))
        #expect(frames["FilesEntry"] == .filesEntry(
            id: 2,
            entry: FileEntry(name: "App.java", kind: .known(.file), target: .known(.none), size: 12, mtimeNanos: 7, mode: 0o600),
            version: "51:10:12:7.0:7.0"
        ))
        #expect(frames["FilesData"] == .filesData(
            id: 3, version: "51:10:12:7.0:7.0", bytes: Array("class App {}".utf8), eof: true, whole: true,
            digest: "42f26956ba1a845d48ac0db6270beddc5d864212ef56efe8a7964871297b9da3"
        ))
        #expect(frames["FilesChanged"] == .filesChanged(paths: ["/home/dev/workspace", "/home/dev/workspace/App.java"]))
        #expect(frames["FilesTick"] == .filesTick)
        #expect(frames["FilesRefused"] == .filesRefused(id: 4, kind: .known(.loop), message: "/home/dev/workspace/self leads back to itself."))
        #expect(frames["FilesWrite"] == .filesWrite(id: 5, path: "/home/dev/workspace/App.java", base: "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824", seen: "51:10:12:7.0:7.0", size: 13))
        #expect(frames["FilesCreate"] == .filesCreate(id: 6, path: "/home/dev/workspace/notes", folder: true))
        #expect(frames["FilesMove"] == .filesMove(id: 7, from: "/home/dev/workspace/a.md", to: "/home/dev/workspace/b.md"))
        #expect(frames["FilesRemove"] == .filesRemove(id: 8, path: "/home/dev/workspace/old"))
        #expect(frames["FilesWritten"] == .filesWritten(id: 5, digest: "a948904f2f0f479b8f8197694b30184b0d2ed1c1cd2a1ec0fb85d299a192a447", version: "51:11:13:8.0:8.0"))
        #expect(frames["FilesConflict"] == .filesConflict(id: 5, digest: "absent"))
        #expect(frames["FilesDone"] == .filesDone(id: 6))
        #expect(frames["FilesChanges"] == .filesChanges(id: 9))
        #expect(frames["FilesChangeList"] == .filesChangeList(FileChangeList(
            id: 9, tookMillis: 41, root: "/home/dev/workspace", branch: "main",
            entries: [
                FileChange(path: "/home/dev/workspace/App.java", state: .known(.modified), from: ""),
                FileChange(path: "/home/dev/workspace/New.java", state: .known(.renamed), from: "/home/dev/workspace/Old.java"),
                FileChange(path: FileName([0x2F, 0x62, 0xFF]), state: .known(.untracked), from: ""),
            ],
            ignored: ["/home/dev/workspace/node_modules"],
            truncated: false, more: false
        )))
        #expect(frames["FilesDiff"] == .filesDiff(id: 10, path: "/home/dev/workspace/App.java"))
        #expect(frames["FilesDiffData"] == .filesDiffData(id: 10, bytes: Array("@@ -1 +1 @@\n-a\n+b\n".utf8), eof: true))
        #expect(frames["DropBegin"] == .dropBegin(DropBegin(
            folder: "/home/dev/workspace", session: "", items: 3, bytes: 11,
            tops: ["report.pdf", "docs"]
        )))
        #expect(frames["DropReady"] == .dropReady(transfer: "0123456789abcdef0123456789abcdef", free: 1 << 30))
        #expect(frames["DropEntry"] == .dropEntry(DropEntry(
            path: "docs/notes.md", folder: false, executable: true, mtimeSeconds: 1_700_000_000, size: 5
        )))
        #expect(frames["DropBytes"] == .dropBytes(deflated: false, bytes: Array("hello".utf8)))
        if case let .dropFileEnd(sha256) = frames["DropFileEnd"] {
            #expect(sha256.count == 32)
        } else {
            Issue.record("DropFileEnd is \(String(describing: frames["DropFileEnd"]))")
        }
        #expect(frames["DropProgress"] == .dropProgress(entry: 1, received: 5))
        #expect(frames["DropEnd"] == .dropEnd)
        #expect(frames["DropLanded"] == .dropLanded(names: ["report 2.pdf", "docs"]))
        #expect(frames["DropCancel"] == .dropCancel)
        #expect(
            frames["DropInPlace"]
                == .dropInPlace(
                    kind: .unsure, landed: 1, names: ["report 2.pdf"],
                    message: "Part of the drop is in place, at least 1 of 2: report 2.pdf; the rest may still be put in place, as its landing has not ended."
                ))
        #expect(frames["DropResume"] == .dropResume(transfer: "0123456789abcdef0123456789abcdef"))
        #expect(frames["Err"] == .refused(HostRefusal(
            message: "You do not hold the write token.",
            remedy: [
                .words("Run "),
                .command(run: .known(.sail), verb: "session", args: ["take", "lounge"]),
                .words(" to take it."),
            ],
            code: "login_not_stored"
        )))
    }

    /// A name that is not UTF-8 is kept as its bytes, so it addresses its own file, and is shown with
    /// the replacement character; a request for it sends those bytes back.
    @Test func aNameThatIsNotUTF8IsItsBytesAndShownReplaced() throws {
        guard case let .filesListing(listing) = try decoded(try golden("FilesListing")) else {
            Issue.record("no listing")
            return
        }
        let bad = try #require(listing.entries.last?.name)
        #expect(bad.bytes == [0x62, 0x61, 0x64, 0xFF, 0x6E])
        #expect(bad.shown == "bad\u{FFFD}n")
        let asked = try FrameCodec.encode(.filesStat(id: 9, path: bad))
        #expect(Array(asked.suffix(5)) == [0x62, 0x61, 0x64, 0xFF, 0x6E], "the bytes, not the replacement")
        #expect(try decoded(asked) == .filesStat(id: 9, path: bad))
        #expect(FileName([0x62, 0xFF]) != FileName([0x62, 0xFE]), "two bad names stay two")
    }

    @Test func theFilesWordsAndTheTicketWordsAreTheHostsInItsOrder() throws {
        #expect(FileKind.allCases.map(\.rawValue) == (try Goldens.vocabulary("file_kinds")))
        #expect(FileRefusal.allCases.map(\.rawValue) == (try Goldens.vocabulary("file_refusals")))
        #expect(ChangeState.allCases.map(\.rawValue) == (try Goldens.vocabulary("change_states")))
        #expect(TicketAction.allCases.map(\.rawValue) == (try Goldens.vocabulary("ticket_actions")))
        #expect(TicketRefusal.allCases.map(\.rawValue) == (try Goldens.vocabulary("ticket_refusals")))
    }

    @Test func aRefusalWithoutItsRemedyIsTruncatedNotReadAsWords() throws {
        let err = try golden("Err")
        let message = 4 + Int(try decodedLength(err, at: 5))
        let bare = lengthPrefixed(Array(err[4 ..< 5 + message]))
        #expect(throws: TerminalWireError.truncated) { try decoded(bare) }
    }

    @Test func aRunnerTheClientDoesNotKnowIsKeptAsTheHostSpelledItAndEncodesAsItCame() throws {
        let err = try golden("Err")
        let runner = try #require(range(of: "SAIL", in: err))
        var grown = err
        grown.replaceSubrange(runner, with: Array("TUGS".utf8))
        let frame = try decoded(grown)
        #expect(frame == .refused(HostRefusal(
            message: "You do not hold the write token.",
            remedy: [
                .words("Run "),
                .command(run: .unknown("TUGS"), verb: "session", args: ["take", "lounge"]),
                .words(" to take it."),
            ],
            code: "login_not_stored"
        )))
        #expect(try FrameCodec.encode(frame) == grown)
    }

    @Test func onlyTheByteOneReadsAsTrueAsTheHostReadsIt() throws {
        var replay = try golden("ReplayBegin")
        #expect(try decoded(replay) == .replayBegin(safe: true, resumed: true, offset: 4096))
        replay[5] = 2
        #expect(try decoded(replay) == .replayBegin(safe: false, resumed: true, offset: 4096))
        replay[5] = 0
        #expect(try decoded(replay) == .replayBegin(safe: false, resumed: true, offset: 4096))
    }

    /// A frame cut short is truncated, unless it ends where an older peer's ended, before a field appended since (its first, its
    /// bool, then the int64 after it), which is a frame of that peer's, its absent fields read as their defaults.
    @Test func everyFrameCutShortIsTruncatedNeverAFrame() throws {
        let beforeResume = Dictionary(try Goldens.frames("frames-legacy/before-resume.json").map { ($0.name, $0.wire.count - 4) }, uniquingKeysWith: { first, _ in first })
        let beforeReads = Dictionary(try Goldens.frames("frames-legacy/before-reads.json").map { ($0.name, $0.wire.count - 4) }, uniquingKeysWith: { first, _ in first })
        let beforeProgram = Dictionary(try Goldens.frames("frames-legacy/before-program.json").map { ($0.name, $0.wire.count - 4) }, uniquingKeysWith: { first, _ in first })
        for (name, wire) in try Goldens.frames() {
            let payload = Array(wire.dropFirst(4))
            var olderEnds: Set<Int> = []
            if let end = beforeResume[name], end < payload.count {
                olderEnds.insert(end)
                olderEnds.insert(end + 1)
            }
            if let end = beforeReads[name], end < payload.count {
                olderEnds.insert(end)
            }
            if let end = beforeProgram[name], end < payload.count {
                olderEnds.insert(end)
            }
            let ends = payload.count <= 1024
                ? Array(0 ..< payload.count)
                : Array(0 ..< 512) + Array(stride(from: 512, to: payload.count - 512, by: 4093)) + Array(payload.count - 512 ..< payload.count)
            for end in ends where !olderEnds.contains(end) {
                #expect(throws: TerminalWireError.truncated, "\(name) cut at \(end)") {
                    try FrameCodec.decode(payload: payload[..<end])
                }
            }
        }
    }

    @Test func aPagePlacingOtherThanItsSessionsIsMalformed() throws {
        var page = Array(try golden("Sessions").dropFirst(4))
        let loungePlace = field("harbor") + field("dock") + field("uday") + 8 + field("")
            + field("claude-code") + field("bypassPermissions") + 2
        let shellPlace = 3 * field("") + 8 + field("") + 2 * field("") + 2
        let programs = 4 + field("claude") + field("") + field("") + field("")
        let places = page.count - programs - 4 - loungePlace - shellPlace
        page.replaceSubrange(places ..< places + 4, with: [0, 0, 0, 3])
        #expect(throws: TerminalWireError.malformed("a page places 3 sessions but holds 2")) {
            try FrameCodec.decode(payload: page)
        }
    }

    @Test func aPageNamingOtherThanItsSessionsProgramsIsMalformed() throws {
        var page = Array(try golden("Sessions").dropFirst(4))
        let programs = 4 + field("claude") + field("") + field("") + field("")
        let start = page.count - programs
        page.replaceSubrange(start ..< start + 4, with: [0, 0, 0, 3])
        #expect(throws: TerminalWireError.malformed("a page names 3 programs but holds 2")) {
            try FrameCodec.decode(payload: page)
        }
    }

    @Test func aFieldClaimingMoreBytesThanTheFrameHoldsIsTruncated() throws {
        var hello = try golden("Hello")
        hello.replaceSubrange(5 ..< 9, with: bigEndian(Int32.max))
        #expect(throws: TerminalWireError.truncated) { try FrameCodec.decode(payload: hello.dropFirst(4)) }
    }

    @Test func aNegativeFieldLengthOrCountIsMalformed() throws {
        var hello = try golden("Hello")
        hello.replaceSubrange(5 ..< 9, with: bigEndian(-1))
        #expect(throws: TerminalWireError.malformed("a field claims -1 bytes")) {
            try FrameCodec.decode(payload: hello.dropFirst(4))
        }
        var sessions = try golden("Sessions")
        sessions.replaceSubrange(5 ..< 9, with: bigEndian(-2))
        #expect(throws: TerminalWireError.malformed("a list claims -2 entries")) {
            try FrameCodec.decode(payload: sessions.dropFirst(4))
        }
    }

    /// A drop in place is decoded only as the runner sends one: partly, unsure or unflushed, at most
    /// ``Frame/dropNames`` names, never more names than it has in place.
    @Test func aDropInPlaceOfAnotherKindOrMoreNamesThanItHoldsIsMalformed() throws {
        func decoded(_ frame: Frame) throws -> Frame { try FrameCodec.decode(payload: try FrameCodec.encode(frame).dropFirst(4)) }
        #expect(throws: TerminalWireError.malformed("a drop in place of kind failed")) {
            try decoded(.dropInPlace(kind: .failed, landed: 1, names: ["a"], message: "m"))
        }
        var unknown = try FrameCodec.encode(.dropInPlace(kind: .partly, landed: 1, names: ["a"], message: "m"))
        unknown.replaceSubrange(9 ..< 15, with: Array("pastly".utf8))
        #expect(throws: TerminalWireError.malformed("a drop in place of kind pastly")) {
            try FrameCodec.decode(payload: unknown.dropFirst(4))
        }
        #expect(throws: TerminalWireError.malformed("a drop in place names 2 of 1")) {
            try decoded(.dropInPlace(kind: .partly, landed: 1, names: ["a", "b"], message: "m"))
        }
        let most = Array(repeating: FileName("n"), count: Frame.dropNames + 1)
        #expect(throws: TerminalWireError.malformed("a drop in place names 1001 of 5000")) {
            try decoded(.dropInPlace(kind: .unflushed, landed: 5_000, names: most, message: "m"))
        }
        let full = Frame.dropInPlace(kind: .unflushed, landed: 5_000, names: Array(most.dropLast()), message: "m")
        #expect(try decoded(full) == full)
        let unsure = Frame.dropInPlace(kind: .unsure, landed: 0, names: [], message: "m")
        #expect(try decoded(unsure) == unsure)
    }

    @Test func aStringThatIsNotUTF8IsMalformed() throws {
        var hello = try golden("Hello")
        hello[9] = 0xFF
        #expect(throws: TerminalWireError.malformed("a string is not UTF-8")) {
            try FrameCodec.decode(payload: hello.dropFirst(4))
        }
    }

    @Test func aRemedyPartOfAnUnknownKindIsMalformed() throws {
        var err = try golden("Err")
        let message = 4 + Int(try decodedLength(err, at: 5))
        err[5 + message + 4] = 7
        #expect(throws: TerminalWireError.malformed("a remedy part of kind 7")) {
            try FrameCodec.decode(payload: err.dropFirst(4))
        }
    }

    @Test func aTypeTheHostNeverWritesIsUnknown() throws {
        #expect(throws: TerminalWireError.unknownType(99)) { try FrameCodec.decode(payload: [99]) }
        #expect(try FrameCodec.known(payload: [99, 1, 2]) == nil, "a type this build does not know is skipped")
        #expect(try FrameCodec.known(payload: [22]) == .replayEnd)
        #expect(throws: TerminalWireError.truncated) { try FrameCodec.known(payload: [20, 0]) }
        for retired: UInt8 in [12, 36, 37] {
            #expect(throws: TerminalWireError.unknownType(retired), "the terminal upload's frame \(retired) is no frame") {
                try FrameCodec.decode(payload: [retired, 0, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
            }
        }
        #expect(throws: TerminalWireError.truncated) { try FrameCodec.decode(payload: []) }
    }

    @Test func theLargestPayloadIsTheLargestTheHostSends() throws {
        #expect(FrameCodec.maxPayload == (try Goldens.maxPayload()))
    }

    @Test func aFrameLargerThanTheHostAcceptsIsRefusedBeforeItIsSent() throws {
        let largest = FrameCodec.maxPayload - 13
        #expect(try FrameCodec.encode(.input(sequence: 1, bytes: Array(repeating: 0, count: largest))).count
            == 4 + FrameCodec.maxPayload)
        #expect(throws: TerminalWireError.lengthOutOfRange(FrameCodec.maxPayload + 1)) {
            try FrameCodec.encode(.input(sequence: 1, bytes: Array(repeating: 0, count: largest + 1)))
        }
    }

    @Test func theHandshakeIsTheHostsMagicAndAnyOtherIsAnotherProtocol() throws {
        #expect(Handshake.magic == (try Goldens.magic()))
        try Handshake.check(peer: Goldens.magic())
        for other in ["SAILPTY9", "SAILPT11", "SAIL"] {
            #expect(throws: TerminalWireError.otherProtocol) { try Handshake.check(peer: Array(other.utf8)) }
        }
        #expect(throws: TerminalWireError.otherProtocol) { try Handshake.check(peer: Goldens.magic() + [0x33]) }
    }

    /// Multi-client session geometry goldens: an observer attaching to a 110x32 session sees its
    /// geometry, replay, and writer; after taking the keyboard and resizing to 56x20, the new
    /// writer sees only its `WriterChanged` (never an echoed `Resized`) while the displaced writer
    /// sees `WriterChanged` followed by `Resized(56x20)`.
    @Test func sessionSizeGoldensMatchMultiClientAttachAndTakeoverWireContract() throws {
        func load(_ path: String) throws -> [Frame] {
            var result: [Frame] = []
            for (name, wire) in try Goldens.frames(path) {
                let frame = try FrameCodec.decode(payload: wire.dropFirst(4))
                #expect(messageName(of: frame) == name)
                result.append(frame)
            }
            return result
        }

        #expect(try load("session-size/observer-attach.json") == [
            .resized(TerminalSize(columns: 110, rows: 32)),
            .replayBegin(safe: true, resumed: false, offset: 5),
            .output(lastInputSequence: -1, bytes: Array("READY".utf8)),
            .replayEnd,
            .writerChanged(fde: "uday", yours: false),
        ])
        #expect(try load("session-size/client-b-after-takeover.json") == [
            .writerChanged(fde: "uday", yours: true),
        ])
        #expect(try load("session-size/writer-a-after-takeover.json") == [
            .writerChanged(fde: "uday", yours: false),
            .resized(TerminalSize(columns: 56, rows: 20)),
        ])
    }
}

let lounge = SessionInfo(
    name: "lounge", instanceID: "inst-1", live: true, attached: 2, writerFDE: "uday",
    room: "harbor-design", command: ["claude", "--permission-mode", "bypassPermissions"], project: "harbor",
    workspace: "dock", opener: "uday", createdAtMillis: 1_763_460_000_000,
    agent: SessionAgent(harness: "claude-code", mode: "bypassPermissions"),
    program: SessionProgram(argv0: "claude", argv1: "")
)
let shell = SessionInfo(
    name: "shell", instanceID: "inst-2", live: false, attached: 0, writerFDE: "", room: "", command: ["bash"]
)

func golden(_ name: String) throws -> [UInt8] {
    guard let wire = try Goldens.frames().first(where: { $0.name == name })?.wire else {
        throw GoldenError(reason: "no \(name) frame")
    }
    return wire
}

func decoded(_ wire: [UInt8]) throws -> Frame {
    try FrameCodec.decode(payload: wire.dropFirst(4))
}

func bigEndian(_ value: Int32) -> [UInt8] {
    withUnsafeBytes(of: value.bigEndian, Array.init)
}

func lengthPrefixed(_ payload: [UInt8]) -> [UInt8] {
    bigEndian(Int32(payload.count)) + payload
}

func decodedLength(_ wire: [UInt8], at offset: Int) throws -> Int32 {
    wire[offset ..< offset + 4].reduce(Int32(0)) { $0 << 8 | Int32($1) }
}


/// The bytes a string field takes: its length and its UTF-8.
func field(_ text: String) -> Int {
    4 + text.utf8.count
}
