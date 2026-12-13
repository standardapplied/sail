import Foundation
import SailAPI
@testable import SailChat
import SailFiles
import SailKitTestSupport
import SailTerminal
import SailTerminalWire
import Synchronization
import Testing

/// What is dropped or pasted on a chat, against a played desk and a played runner door: each item a
/// chip uploaded at once into the chat's own drops folder, what a chip says while it uploads, once
/// it landed and when it did not, the limits said before a byte, and what Send does with them.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ChatAttachmentsTests {
    /// A chat with a box of attachments, its uploads on `door`, and every path the box deleted.
    @MainActor final class Bench {
        let desk: ChatDesk, door: FakeRunnerDoor, disk: DropDisk, readers = ChatReaders()
        let conversation: ChatConversation
        private(set) var box: ChatAttachments
        private(set) var deleted: [String] = []
        private let start: @MainActor (DropRequest) -> FileDrop

        init(_ desk: ChatDesk, chat: String? = nil, transport: (any Transport)? = nil, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) throws {
            let door = try FakeRunnerDoor()
            (self.desk, self.door, disk) = (desk, door, try DropDisk())
            conversation = SailChatTests.conversation(transport ?? desk, chat: chat, readers: readers)
            start = { FileDrop($0, door: .runner(RunnerTickets(door)), on: .mac, timeout: Patience.answer, retry: .zero, now: now) { _ in } }
            box = ChatAttachments(start: start) { _ in }
            box = fresh()
            conversation.attachments = box
            if chat != nil { conversation.follow(readers) }
        }

        private func fresh() -> ChatAttachments {
            ChatAttachments(start: start) { [unowned self] in deleted.append($0) }
        }

        /// The app quit and is back: a box that knows nothing of the one before, which was never
        /// ended, so what that one landed and did not send is in the folder still.
        func quitAndBack() {
            box = fresh()
            conversation.attachments = box
        }

        func attach(_ sources: String...) async -> String? {
            await conversation.attach(sources, following: readers)
        }

        func send(_ text: String) async -> String? {
            await conversation.send(text, following: readers)
        }

        var states: [ChatAttachments.Chip.State] {
            box.chips.map(\.state)
        }

        func folder() throws -> String {
            "/home/dev/.sail/drops/\(try #require(conversation.chat))"
        }

        /// What the door holds of the chat's upload named `name`.
        func stored(_ name: String) throws -> [UInt8]? {
            door.file("/drops/\(try #require(conversation.chat))/\(name)")
        }
    }

    static func until(_ holds: @MainActor () -> Bool) async {
        while !holds(), !Task.isCancelled {
            await Task.yield()
        }
    }

    /// The attachments of every message posted to `desk`, in order: nil where the key was not sent.
    static func attached(_ desk: ChatDesk) -> [[String]?] {
        desk.requests.filter { $0.path.hasSuffix("/messages") }.map { request in
            request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["attachments"] as? [String]
        }
    }

    static func rows(_ bench: Bench) -> [ChatModel.Kind] {
        bench.conversation.model.rows.map(\.kind).filter { if case .said = $0 { true } else { false } }
    }

    /// A file of `megabytes` that takes no room on the disk: only its size is read before a refusal.
    static func sparse(_ disk: DropDisk, _ name: String, megabytes: UInt64) throws -> String {
        let path = try disk.file(name, [])
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.truncate(atOffset: megabytes << 20)
        try handle.close()
        return path
    }

    @Test func anItemAttachedToAnOpenChatUploadsIntoItsFolderAndItsChipSaysHowFarThenWhereItIs() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        try bench.disk.file("shots/a.bin", [UInt8](repeating: 1, count: 600 << 10))
        try bench.disk.file("shots/b.bin", [UInt8](repeating: 2, count: 700 << 10))
        let paused = DropPause(bench.door, after: 700 << 10)
        var changes = 0
        bench.box.onChange = { changes += 1 }
        #expect(await bench.attach(bench.disk.path("shots")) == nil)
        let chip = try #require(bench.box.chips.first)
        #expect(chip.name == "shots" && chip.size == 1300 << 10 && chip.source == bench.disk.path("shots") && chip.state == .uploading(fraction: 0))
        await Self.until { paused.reached && bench.states == [.uploading(fraction: Double(600 << 10) / Double(1300 << 10))] }
        #expect(bench.box.uploading && changes >= 2)
        paused.go()
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [.landed(path: "/home/dev/.sail/drops/\(five)/1-shots")])
        #expect(try bench.stored("1-shots/b.bin")?.count == 700 << 10)
        #expect(posts(bench.desk, ending: "/chats") == 0 && posts(bench.desk, ending: "/messages") == 0, "nothing is sent until Send")
        bench.conversation.stopFollowing()
    }

    @Test func aNewChatIsOpenedAtTheFirstAttachmentOnceThenUploads() async throws {
        let bench = try Bench(try ChatDesk())
        var bound: [String] = []
        bench.conversation.onOpened = { chat in
            bound.append(chat)
            return true
        }
        let shot = try bench.disk.file("shot.png", [9]), log = try bench.disk.file("build.log", [7, 7])
        async let first = bench.attach(shot), second = bench.attach(log)
        #expect(await first == nil)
        #expect(await second == nil)
        await Self.until { !bench.box.uploading }
        let chat = try #require(bench.conversation.chat)
        #expect(bound == [chat] && posts(bench.desk, ending: "/chats") == 1 && posts(bench.desk, ending: "/messages") == 0)
        #expect(Set(bench.box.chips.map(\.name)) == ["shot.png", "build.log"])
        #expect(Set(bench.box.chips.compactMap(\.path)).count == 2 && bench.door.dropped.count { $0 == "begin" } == 2)
        #expect(try bench.stored("1-shot.png") == [9] || bench.stored("1-build.log") == [7, 7])
        bench.conversation.stopFollowing()
    }

    @Test func aRefusedOpenIsSaidAndNothingIsUploaded() async throws {
        let desk = try ChatDesk()
        desk.refuse(.open, as: "refusal-workspace-stopped")
        let bench = try Bench(desk)
        let words = try #require(await bench.attach(try bench.disk.file("shot.png", [9])))
        #expect(words.contains("stopped") && bench.conversation.chat == nil && bench.box.chips.isEmpty && bench.door.dropped.isEmpty)
    }

    /// A name with a space, quotes, a newline, a leading dash or letters outside ASCII goes up under
    /// a name a shell reads as it is, and two of one name both land; the chip keeps the person's own.
    @Test func everyNameIsUploadedUnderASafeOneAndTheChipShowsThePersonsOwn() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        let odd = try bench.disk.file("odd/-rf \"it's\"\n.png", [1]), accented = try bench.disk.file("Cafe\u{301}.txt", [2])
        let same = try bench.disk.file("other/Cafe\u{301}.txt", [3])
        #expect(await bench.conversation.attach([odd, accented, same], following: bench.readers) == nil)
        await Self.until { !bench.box.uploading }
        let folder = try bench.folder()
        #expect(bench.box.chips.map(\.name) == ["-rf \"it's\"\n.png", "Caf\u{E9}.txt", "Caf\u{E9}.txt"])
        #expect(bench.states == ["1--rf--it-s--.png", "2-Caf--.txt", "3-Caf--.txt"].map { .landed(path: "\(folder)/\($0)") })
        #expect(try bench.stored("1--rf--it-s--.png") == [1])
        #expect(try bench.stored("2-Caf--.txt") == [2])
        #expect(try bench.stored("3-Caf--.txt") == [3])
        #expect(bench.door.dropped.count { $0 == "begin" } == 3, "each chip is a drop of its own")
        bench.conversation.stopFollowing()
    }

    @Test func moreThanTwentyFilesAreRefusedInWordsBeforeAnyUpload() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        let files = try (1 ... 20).map { try bench.disk.file("\($0).txt", [UInt8($0)]) }, one = try bench.disk.file("21.txt", [21])
        #expect(await bench.conversation.attach(files + [one], following: bench.readers) == "A message takes up to 20 files.")
        #expect(bench.box.chips.isEmpty && bench.door.dropped.isEmpty)
        #expect(await bench.conversation.attach(files, following: bench.readers) == nil)
        #expect(bench.box.chips.count == 20)
        #expect(await bench.attach(one) == "A message takes up to 20 files.", "the twenty-first, added to a full box")
        await Self.until { !bench.box.uploading }
        #expect(bench.box.chips.count == 20 && bench.door.dropped.count { $0 == "begin" } == 20)
        bench.conversation.stopFollowing()
    }

    @Test func moreThanAMessageTakesIsRefusedInWordsBeforeAnyUpload() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        let walk = try Self.sparse(bench.disk, "dock-walk.mov", megabytes: 300)
        #expect(await bench.attach(walk, try bench.disk.file("a.txt", [1])) == "dock-walk.mov is 300 MB. A message takes up to 256 MB. Drop it on Files.")
        #expect(bench.box.chips.isEmpty && bench.door.dropped.isEmpty)
        let half = try Self.sparse(bench.disk, "half.bin", megabytes: 128), rest = try Self.sparse(bench.disk, "rest.bin", megabytes: 129)
        #expect(await bench.attach(half, rest) == "A message takes up to 256 MB.")
        #expect(bench.box.chips.isEmpty && bench.door.dropped.isEmpty)
        bench.conversation.stopFollowing()
    }

    @Test func aChipRemovedWhileItUploadsStopsItsUploadAndTheNextOneRuns() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        let paused = DropPause(bench.door)
        let big = try bench.disk.file("big.bin", [UInt8](repeating: 3, count: DropPause.unsent)), small = try bench.disk.file("small.txt", [4])
        #expect(await bench.attach(big, small) == nil)
        await Self.until { paused.reached }
        bench.box.remove(try #require(bench.box.chips.first).id)
        #expect(bench.box.chips.map(\.name) == ["small.txt"])
        paused.go()
        await Self.until { !bench.box.uploading }
        // The door reads the cancel on a thread of its own, after the client is done: the next chip's
        // drop may land before it has, so the cancel is awaited, not read at the moment the box idles.
        await Self.until { bench.door.dropped.contains("cancel") }
        #expect(bench.deleted.isEmpty)
        #expect(try bench.stored("1-big.bin") == nil)
        #expect(try bench.stored("2-small.txt") == [4])
        #expect(bench.states == [.landed(path: "\(try bench.folder())/2-small.txt")])
        bench.conversation.stopFollowing()
    }

    @Test func aLandedChipRemovedDeletesItsFileAndSendGoesWithoutIt() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        #expect(await bench.attach(try bench.disk.file("shot.png", [9])) == nil)
        await Self.until { !bench.box.uploading }
        let chip = try #require(bench.box.chips.first)
        bench.box.remove(chip.id)
        bench.box.remove(chip.id)
        #expect(bench.deleted == ["\(try bench.folder())/1-shot.png"] && bench.box.chips.isEmpty)
        #expect(await bench.send("look") == nil)
        #expect(Self.attached(bench.desk) == [nil], "a message that carries nothing says nothing of it")
        bench.conversation.stopFollowing()
    }

    /// A refusal the same item would meet again offers no Try Again; one the person can change does.
    @Test(arguments: [(FileRefusal.tooLarge, false), (.noSpace, true)])
    func anUploadTheRunnerRefusedSaysSoOnItsChipAndTryAgainSendsItAgain(kind: FileRefusal, again: Bool) async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        bench.door.refuseNextDrop(kind, saying: "The runner's own words.")
        #expect(await bench.attach(try bench.disk.file("a.txt", [1])) == nil)
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [.refused("The runner's own words.", again: again)] && bench.box.refused)
        bench.box.tryAgain(try #require(bench.box.chips.first).id)
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [again ? .landed(path: "\(try bench.folder())/1-a.txt") : .refused("The runner's own words.", again: false)])
        #expect(bench.door.dropped.count { $0 == "begin" } == (again ? 2 : 1))
        bench.box.remove(try #require(bench.box.chips.first).id)
        #expect(bench.deleted == (again ? ["\(try bench.folder())/1-a.txt"] : []), "a chip that never landed has no file to delete")
        bench.conversation.stopFollowing()
    }

    /// A drop already landing lands: a chip removed while the runner's answer was awaited has its
    /// file deleted once the answer says it is there.
    @Test func aChipRemovedWhileItsUploadLandsHasItsFileDeleted() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        bench.door.withholdLandings()
        #expect(await bench.attach(try bench.disk.file("shot.png", [9])) == nil)
        await Self.until { bench.door.dropped.last == "end" }
        bench.box.remove(try #require(bench.box.chips.first).id)
        #expect(bench.deleted.isEmpty)
        await Self.until { !bench.deleted.isEmpty }
        #expect(bench.deleted == ["\(try bench.folder())/1-shot.png"] && bench.box.chips.isEmpty)
        bench.conversation.stopFollowing()
    }

    /// What the runner answers of a landing, as the chip says it: in place though not saved is
    /// landed; maybe in place is never sent again; not in place may be.
    @Test(arguments: [(FileRefusal.unflushed, true, false), (.unsure, false, false), (.partly, false, true)])
    func whatTheRunnerSaysOfTheLandingIsWhatTheChipSays(kind: FileRefusal, landed: Bool, again: Bool) async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five), words = "The runner's words of the landing."
        bench.door.answerLandings(.dropInPlace(kind: kind, landed: landed ? 1 : 0, names: landed ? ["1-a.txt"] : [], message: words))
        #expect(await bench.attach(try bench.disk.file("a.txt", [1])) == nil)
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [landed ? .landed(path: "\(try bench.folder())/1-a.txt") : .refused(words, again: again)])
        bench.conversation.stopFollowing()
    }

    /// A link is never followed: its chip says so in the drop's own words. And a runner that says a
    /// drop landed without naming where leaves a chip that says nothing was uploaded, never a path
    /// made up here.
    @Test func whatDidNotLandUnderANameIsNotAnAttachment() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        let link = bench.disk.path("link.txt")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: try bench.disk.file("a.txt", [1]))
        #expect(await bench.attach(link) == nil)
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [.refused("Nothing here can be dropped: links, and what is neither a file nor a folder, are skipped.", again: true)])
        bench.box.remove(try #require(bench.box.chips.first).id)
        bench.door.answerLandings(.dropLanded(names: []))
        #expect(await bench.attach(bench.disk.path("a.txt")) == nil)
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [.refused("Nothing was uploaded.", again: false)])
        #expect(await bench.send("look") == "look" && posts(bench.desk, ending: "/messages") == 0)
        bench.conversation.stopFollowing()
    }

    @Test func aLinkCutForTwoMinutesIsSaidOnTheChipAndTryAgainUploads() async throws {
        let began = ContinuousClock.now, asked = Mutex(0)
        let bench = try Bench(try ChatDesk("chat-items"), chat: five) {
            asked.withLock { asked in
                asked += 1
                return asked == 1 ? began : began + FileDrop.resumable + .seconds(1)
            }
        }
        bench.door.cutDrop(after: 1)
        #expect(await bench.attach(try bench.disk.file("shot.png", [7, 7])) == nil)
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [.refused("Lost dock for 2 minutes. Nothing was uploaded.", again: true)])
        bench.box.tryAgain(try #require(bench.box.chips.first).id)
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [.landed(path: "\(try bench.folder())/1-shot.png")])
        bench.conversation.stopFollowing()
    }

    @Test func aFileThatIsNotThereSaysSoOnItsChip() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        #expect(await bench.attach(bench.disk.path("gone.png")) == nil)
        await Self.until { !bench.box.uploading }
        guard case .refused(_, again: true)? = bench.states.first else {
            Issue.record("the chip says \(bench.states)")
            return
        }
        #expect(bench.box.chips.first?.size == 0 && bench.door.file("/drops/\(five)/1-gone.png") == nil)
        bench.conversation.stopFollowing()
    }

    @Test func sendWhileOneUploadsWaitsSayingSoAndSendsOnceWithWhatLanded() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        let paused = DropPause(bench.door)
        #expect(await bench.attach(try bench.disk.file("shot.png", [UInt8](repeating: 5, count: 1 << 20))) == nil)
        await Self.until { paused.reached }
        async let back = bench.send("look")
        await Self.until { bench.conversation.waitingForUploads }
        #expect(bench.conversation.box.waits == "Waiting for uploads" && bench.conversation.composer.verb == nil)
        let second = Task { await bench.send("and this") }
        #expect(posts(bench.desk, ending: "/messages") == 0)
        paused.go()
        #expect(await back == nil)
        #expect(await second.value == "and this", "a second message while the first waits is given back")
        let path = "\(try bench.folder())/1-shot.png"
        #expect(said(bench.desk) == ["look"] && Self.attached(bench.desk) == [[path]])
        #expect(bench.box.chips.isEmpty && bench.deleted.isEmpty, "the files are the message's now")
        #expect(!bench.conversation.waitingForUploads && bench.conversation.box.waits == nil && bench.conversation.composer.verb != nil)
        await Self.until { Self.rows(bench).last == .said("look", attachments: [path]) }
        bench.conversation.stopFollowing()
    }

    @Test func sendWithAChipNotUploadedSendsNothingAndGivesTheTextBack() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        bench.door.refuseNextDrop(.noSpace, saying: "The workspace's disk is full.")
        #expect(await bench.attach(try bench.disk.file("a.txt", [1]), try bench.disk.file("b.txt", [2])) == nil)
        await Self.until { !bench.box.uploading }
        #expect(await bench.send("look") == "look")
        #expect(posts(bench.desk, ending: "/messages") == 0 && bench.box.chips.count == 2 && bench.conversation.model.sending.isEmpty)
        bench.box.remove(try #require(bench.box.chips.first).id)
        #expect(await bench.send("look") == nil)
        #expect(Self.attached(bench.desk) == [["\(try bench.folder())/2-b.txt"]])
        bench.conversation.stopFollowing()
    }

    @Test func aMessageOfAttachmentsAloneIsSent() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        #expect(bench.conversation.box.verb(for: " ") == nil && !bench.conversation.box.attached)
        #expect(await bench.send(" ") == " " && posts(bench.desk, ending: "/messages") == 0)
        #expect(await bench.attach(try bench.disk.file("shot.png", [9])) == nil)
        await Self.until { !bench.box.uploading }
        #expect(bench.conversation.box.verb(for: " ") == .send && bench.conversation.box.attached)
        #expect(await bench.send("") == nil)
        let path = "\(try bench.folder())/1-shot.png"
        #expect(said(bench.desk) == [""] && Self.attached(bench.desk) == [[path]])
        await Self.until { Self.rows(bench).last == .said("", attachments: [path]) }
        bench.conversation.stopFollowing()
    }

    /// While a card waits for the person's words, a message of attachments alone is a message, not
    /// an empty denial.
    @Test func attachmentsAloneAreNeverAnAnswerToACard() async throws {
        let bench = try Bench(try ChatDesk("chat-items-answered", through: 4), chat: six)
        await Self.until { bench.conversation.redirect != nil }
        #expect(await bench.attach(try bench.disk.file("shot.png", [9])) == nil)
        await Self.until { !bench.box.uploading }
        #expect(await bench.send("") == nil)
        #expect(Self.attached(bench.desk) == [["\(try bench.folder())/1-shot.png"]] && !bench.desk.requests.contains { $0.path.contains("/requests/") })
        bench.conversation.stopFollowing()
    }

    @Test func aSendThatFailsKeepsTheTextAndTheChipsAndTheNextSendTakesThem() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        #expect(await bench.attach(try bench.disk.file("shot.png", [9])) == nil)
        await Self.until { !bench.box.uploading }
        let chips = bench.box.chips
        bench.desk.refuse(.send, as: "refusal-chat-attachment-not-uploaded")
        #expect(await bench.send("look") == nil)
        #expect(bench.conversation.draft("") == "look" && bench.box.chips == chips && bench.deleted.isEmpty)
        #expect(bench.conversation.model.unsent.first?.attachments == chips.compactMap(\.path))
        #expect(await bench.send("look") == nil)
        #expect(Self.attached(bench.desk) == [chips.compactMap(\.path), chips.compactMap(\.path)] && bench.box.chips.isEmpty)
        bench.conversation.stopFollowing()
    }

    /// An answer lost on its way back: the chips come back with the text, and leave again, their
    /// files kept, once the log says the message was taken with them.
    @Test func aSendTakenAfterAllTakesItsChipsWithIt() async throws {
        let desk = try ChatDesk("chat-items"), lossy = LosesAnswers(desk)
        let bench = try Bench(desk, chat: five, transport: lossy)
        bench.conversation.rest()
        #expect(await bench.attach(try bench.disk.file("shot.png", [9])) == nil)
        await Self.until { !bench.box.uploading }
        lossy.lose(1)
        _ = await bench.send("look")
        #expect(bench.box.chips.count == 1, "the chips of a send that seemed lost are the box's again")
        bench.conversation.follow(bench.readers)
        await Self.until { bench.conversation.model.unsent.first?.maybeSent == true }
        #expect(bench.box.chips.isEmpty && bench.deleted.isEmpty)
        #expect(Self.rows(bench).last == .said("look", attachments: ["\(try bench.folder())/1-shot.png"]))
        bench.conversation.stopFollowing()
    }

    @Test func aPaneThatGoesWhileSendWaitsSendsNothingAndStopsTheUpload() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        let paused = DropPause(bench.door)
        #expect(await bench.attach(try bench.disk.file("big.bin", [UInt8](repeating: 3, count: DropPause.unsent))) == nil)
        await Self.until { paused.reached }
        async let back = bench.send("look")
        await Self.until { bench.conversation.waitingForUploads }
        bench.conversation.stopFollowing()
        paused.go()
        #expect(await back == "look")
        await Self.until { bench.door.dropped.last == "cancel" }
        #expect(posts(bench.desk, ending: "/messages") == 0 && bench.box.chips.isEmpty)
        #expect(await bench.attach(try bench.disk.file("late.txt", [1])) == nil)
        #expect(bench.box.chips.isEmpty, "a box whose pane is gone takes nothing more")
    }

    /// A box whose pane went holds nothing: words sent after that go as they would with no box
    /// (a send a sign-in's end meets is kept, never dropped).
    @Test func wordsSentAfterThePaneWentAreSentAsWithNoBox() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        bench.conversation.stopFollowing()
        #expect(await bench.send("look") == nil)
        #expect(said(bench.desk) == ["look"] && Self.attached(bench.desk) == [nil])
    }

    /// The stored name the runner reports is the truth. A file a box landed and never sent, left
    /// in the folder by an app that quit, holds its name: the same name dropped again lands
    /// beside it under a name no message may carry, so that copy is deleted and the item is
    /// uploaded again under the next number, which is the path its chip keeps and Send sends.
    @Test func aNameTheFolderHoldsAlreadyIsUploadedAgainUnderTheNextNumberAndThatPathIsSent() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five), folder = try bench.folder()
        for name in ["shot.png", "shot.png"] {
            #expect(await bench.attach(try bench.disk.file("left/\(name)", [9])) == nil)
        }
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [.landed(path: "\(folder)/1-shot.png"), .landed(path: "\(folder)/2-shot.png")])
        bench.quitAndBack()
        #expect(await bench.attach(try bench.disk.file("shot.png", [7])) == nil)
        await Self.until { !bench.box.uploading }
        #expect(bench.deleted == ["\(folder)/1-shot.png 2", "\(folder)/2-shot.png 2"], "what landed under a name not asked for was left in the folder")
        #expect(bench.states == [.landed(path: "\(folder)/3-shot.png")] && bench.box.chips.map(\.name) == ["shot.png"])
        #expect(try bench.stored("3-shot.png") == [7])
        #expect(await bench.send("look") == nil)
        let sent = try #require(Self.attached(bench.desk).last ?? nil)
        #expect(sent == ["\(folder)/3-shot.png"])
        #expect(sent.allSatisfy { $0.wholeMatch(of: /\/home\/dev\/\.sail\/drops\/[0-9a-f-]{36}\/[0-9]+-[A-Za-z0-9._-]{1,96}/) != nil }, "a path the server's shape refuses was sent")
        bench.conversation.stopFollowing()
    }

    /// A runner that never lands a name as it was sent is not uploaded to for ever: after as many
    /// numbers as a box holds chips the chip says nothing was uploaded, each stray copy deleted,
    /// and Send sends nothing.
    @Test func aNameThatNeverLandsAsSentIsGivenUpInWords() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five), folder = try bench.folder()
        bench.door.answerLandings(.dropLanded(names: ["9-other.txt"]))
        #expect(await bench.attach(try bench.disk.file("a.txt", [1])) == nil)
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [.refused("Nothing was uploaded.", again: true)])
        #expect(bench.door.dropped.count { $0 == "begin" } == ChatAttachments.most)
        #expect(bench.deleted == Array(repeating: "\(folder)/9-other.txt", count: ChatAttachments.most))
        #expect(await bench.send("look") == "look" && posts(bench.desk, ending: "/messages") == 0)
        bench.door.answerLandings(nil)
        bench.box.tryAgain(try #require(bench.box.chips.first).id)
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [.landed(path: "\(folder)/\(ChatAttachments.most + 1)-a.txt")])
        bench.conversation.stopFollowing()
    }

    /// A box that ends holding chips that landed and were never sent deletes their files; the
    /// chips a failed send gave back keep theirs, for the unsent line that sends them again.
    @Test func aBoxThatEndsDeletesWhatLandedUnsentAndKeepsWhatASendGaveBack() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five), folder = try bench.folder()
        #expect(await bench.attach(try bench.disk.file("sent.png", [9])) == nil)
        await Self.until { !bench.box.uploading }
        bench.desk.refuse(.send, as: "refusal-chat-attachment-not-uploaded")
        #expect(await bench.send("look") == nil)
        #expect(await bench.attach(try bench.disk.file("unsent.png", [9]), bench.disk.path("nowhere.png")) == nil)
        await Self.until { !bench.box.uploading }
        #expect(bench.box.chips.count == 3 && bench.deleted.isEmpty)
        bench.conversation.stopFollowing()
        #expect(bench.deleted == ["\(folder)/2-unsent.png"] && bench.box.chips.isEmpty)
        #expect(bench.conversation.model.unsent.first?.attachments == ["\(folder)/1-sent.png"])
    }

    /// A message takes 20 files: chips a failed send gave back, with as many added while it was
    /// on its way, go 20 at a time, the rest staying for the next message.
    @Test func chipsGivenBackWithThoseAddedSinceAreSentAsManyAsAMessageTakes() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        let sources = try (1...ChatAttachments.most).map { try bench.disk.file("\($0).txt", [1]) }
        #expect(await bench.conversation.attach(sources, following: bench.readers) == nil)
        await Self.until { !bench.box.uploading }
        let taken = bench.box.take()
        #expect(await bench.attach(try bench.disk.file("late.txt", [1])) == nil)
        await Self.until { !bench.box.uploading }
        bench.box.giveBack(taken)
        #expect(bench.box.chips.count == ChatAttachments.most + 1)
        #expect(await bench.send("look") == nil)
        #expect(Self.attached(bench.desk).last??.count == ChatAttachments.most && bench.box.chips.map(\.name) == ["late.txt"])
        bench.conversation.stopFollowing()
    }

    @Test func aMessageReadBackFromTheLogCarriesItsAttachmentsAndTheNextIsNumberedOn() async throws {
        let chat = "00000000-0000-7000-8000-000000000024"
        let bench = try Bench(try ChatDesk("chat-items-attached"), chat: chat)
        let folder = "/home/dev/.sail/drops/\(chat)"
        await Self.until { !Self.rows(bench).isEmpty }
        #expect(Self.rows(bench) == [.said("look", attachments: ["\(folder)/1-shot.png", "\(folder)/2-report.pdf"])])
        #expect(["\(folder)/1-shot.png", "\(folder)/2-report.pdf", "\(folder)/12--rf-.txt", "plain"].map(ChatWords.attached) == ["shot.png", "report.pdf", "-rf-.txt", "plain"])
        #expect(await bench.attach(try bench.disk.file("shot.png", [9])) == nil)
        await Self.until { !bench.box.uploading }
        #expect(bench.states == [.landed(path: "\(folder)/3-shot.png")], "a name the chat sent before is not taken again")
        bench.conversation.stopFollowing()
    }

    @Test func aMessageWithoutTheKeyCarriesNothing() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        await Self.until { !Self.rows(bench).isEmpty }
        #expect(Self.rows(bench).first == .said("hi", attachments: []))
        bench.conversation.stopFollowing()
    }

    @Test func anEndedChatTakesNoAttachmentAndSaysWhy() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five)
        bench.desk.end(five)
        await Self.until { bench.conversation.model.ended }
        #expect(await bench.attach(try bench.disk.file("shot.png", [9])) == "This chat has ended, so nothing can be attached.")
        #expect(bench.box.chips.isEmpty && bench.door.dropped.isEmpty)
        bench.conversation.stopFollowing()
    }

    @Test func aChatWithNoBoxAttachesNothing() async throws {
        let desk = try ChatDesk("chat-items"), readers = ChatReaders()
        let plain = conversation(desk, chat: five, readers: readers)
        #expect(await plain.attach(["/tmp/a.png"], following: readers) == nil && !plain.box.attached)
    }

    /// Try Again on a failed turn sends its message again with the files it carried, and leaves
    /// what the box holds for the next message.
    @Test func tryAgainSendsTheMessageAgainWithItsAttachments() async throws {
        let desk = try ChatDesk(), carried = ["/home/dev/.sail/drops/\(six)/1-shot.png"]
        for (type, fields) in [("message", ["text": "look", "attachments": carried]), ("failed", [:]), ("turn_ended", [:])] as [(String, [String: any Sendable])] {
            try desk.append(type, to: six, fields)
        }
        let bench = try Bench(desk, chat: six)
        await Self.until { bench.conversation.model.last == 3 }
        #expect(await bench.attach(try bench.disk.file("next.txt", [1])) == nil)
        await Self.until { !bench.box.uploading }
        let failed = try #require(bench.conversation.model.rows.last { if case .failed = $0.kind { true } else { false } })
        #expect(bench.conversation.retry(failed) == "look")
        await bench.conversation.tryAgain(failed, following: bench.readers)
        #expect(said(desk) == ["look"] && Self.attached(desk) == [carried] && bench.box.chips.count == 1)
        bench.conversation.stopFollowing()
    }

    /// Where only a message's words are drawn (sending, queued), one of attachments alone is its
    /// files' names; and a row is estimated a line taller for each file it carries.
    /// A terminal's drop and a chat's upload in one workspace at once: the chat's chip is a drop of
    /// its own beside the tab's, so it is begun while the tab's drop is under way, the tab's
    /// toast says the terminal's alone and the chip its own, and only the terminal's path is typed.
    @Test func aTerminalsDropAndAChatsUploadInOneWorkspaceRunAtOnceEachSayingItsOwn() async throws {
        let bench = try Bench(try ChatDesk("chat-items"), chat: five), waits = HeldWaits(), door = bench.door
        let drops = Drops(quiet: .milliseconds(300), start: { request in
            FileDrop(request, door: .runner(RunnerTickets(door)), on: .mac, timeout: Patience.answer, retry: .zero, now: { .now }) { _ in }
        }, fetch: { FileDownload($0, door: .runner(RunnerTickets(door)), on: .mac) }, sleep: { await waits.sleep($0) })
        var typed: [String] = []
        drops.onLanded = { request, names in typed.append(request.typed(names) ?? "nothing") }
        let paused = DropPause(door)
        drops.add(.session(project: "harbor", workspace: "dock", session: "in-dock", sources: [try bench.disk.file("shot.png", [UInt8](repeating: 9, count: 4 << 10))], taken: 0))
        await Self.until { paused.reached }
        #expect(await bench.attach(try bench.disk.file("notes.txt", [4])) == nil)
        #expect(bench.states == [.uploading(fraction: 0)] && typed.isEmpty, "the chip is on its way while the terminal's drop is")
        paused.go()
        await Self.until { !bench.box.uploading && !typed.isEmpty }
        #expect(typed == ["/home/dev/.sail/drops/in-dock/1-shot.png "], "the chat's file is typed into no terminal")
        #expect(drops.jobs.map(\.said) == [DropSaid(words: "Uploaded shot.png (4 KB)", detail: "to dock", kind: .copied)], "the tab's toasts say the terminal's drop alone")
        #expect(bench.states == [.landed(path: "\(try bench.folder())/1-notes.txt")])
        #expect(door.file("/drops/in-dock/1-shot.png")?.count == 4 << 10)
        #expect(try bench.stored("1-notes.txt") == [4])
        bench.conversation.stopFollowing()
    }

    @Test func whatStandsForAMessageOfAttachmentsAlone() {
        let paths = ["/home/dev/.sail/drops/c/1-shot.png", "/home/dev/.sail/drops/c/2-a.log"]
        #expect(ChatWords.said("look", attachments: paths) == "look" && ChatWords.said(" ", attachments: paths) == "shot.png, a.log")
        var model = ChatModel()
        _ = model.send("", attachments: paths)
        #expect(model.pending == ["shot.png, a.log"] && model.attachedMost == 2)
        let plain = ChatModel.Row(id: 1, at: Date(), kind: .said("hi", attachments: [])), carrying = ChatModel.Row(id: 1, at: Date(), kind: .said("hi", attachments: paths))
        #expect(carrying.estimate(width: 300) == plain.estimate(width: 300) + 2 * 22)
    }
}
