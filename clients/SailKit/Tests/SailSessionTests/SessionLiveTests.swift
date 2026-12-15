import Foundation
import SailAPI
@testable import SailSession
import Testing

/// The store against a real `sail` server on loopback, started by `scripts/live-check` inside a throwaway VM; skipped anywhere
/// else. Each test waits on the stores' own changes, bounded by its time limit alone, and sets each store beside what the server
/// holds for its person, read fresh. Agents, turns, words and asks are not covered: no harness runs in the VM.
@MainActor
@Suite(.serialized, .enabled(if: Live.url != nil, Live.unset))
struct SessionLiveTests {
    /// Ada starts, opens the walk channel and a thread of her own, posts, hears Bob by the stream alone, and reads; Bob reads after
    /// her; pages of messages and of threads; a refused post in the server's words; a channel and a member that reach her; restricted
    /// threads beyond her page that reach her.
    @Test(.timeLimit(.minutes(10))) func aScriptedWalk() async throws {
        let world = try await LiveWorld.make()
        defer { world.stop() }
        let (a, b) = (world.a, world.b)
        let channel = try Live.value("CHANNEL")
        #expect(a.store.me?.channels.contains { $0.id == channel } == true, "Ada's person holds the walk channel")

        a.store.open(channel: channel)
        try await a.until("hold the walk channel's threads and members") { a.store.threads[channel] != nil && a.store.members[channel] != nil }
        #expect(Set(a.store.members[channel]?.map(\.id) ?? []) == [world.ids.a, world.ids.b])

        let started = try #require(a.store.startThread(in: channel, text: "Ada starts the walk", title: "walk"))
        try await a.until("hold the started thread once") { a.store.threads[channel]?.contains { $0.clientID == started } == true && a.settled }
        #expect(a.store.threads[channel]?.filter { $0.clientID == started }.count == 1, "the new thread is listed once")
        let thread = try #require(a.store.threads[channel]?.first { $0.clientID == started }).id

        a.store.open(thread: thread)
        try await a.until("hold the thread, writable") { a.store.writable && a.store.messages.count == 1 }
        let hello = try #require(a.store.post("hello from Ada"))
        try await a.until("hold the post, answered") { a.store.messages.contains { $0.clientID == hello } && a.settled }
        #expect(a.store.messages.filter { $0.clientID == hello }.count == 1 && a.store.pending.isEmpty, "the post is placed once, and firm")

        b.store.open(channel: channel)
        try await b.until("list Ada's thread") { b.store.threads[channel]?.contains { $0.id == thread } == true }
        b.store.open(thread: thread)
        try await b.until("hold Ada's thread, writable") { b.store.writable }
        let sentBefore = a.transport.sent.count
        let fromBob = try #require(b.store.post("hello from Bob"))
        try await a.until("hear Bob's post") { a.store.messages.contains { $0.clientID == fromBob } }
        #expect(a.gets(since: sentBefore).isEmpty, "Ada heard Bob's post by the stream alone, asking nothing")
        try await a.until("show the walk channel unread") { a.store.me?.channels.first { $0.id == channel }?.unread == true }

        let newest = try #require(a.store.messages.last?.seq)
        a.store.read(thread: thread, through: newest)
        try await a.until("hold her read mark") { a.store.thread?.lastReadSeq == newest && a.settled }
        #expect(a.store.me?.channels.first { $0.id == channel }?.unread == false, "Ada's channel shows read once her only unread thread is")

        _ = try #require(a.store.post("Ada again"))
        try await b.until("show the thread unread to Bob") { b.store.thread?.isUnread == true }
        #expect(b.store.me?.channels.first { $0.id == channel }?.unread == true)
        b.store.read(thread: thread, through: try #require(b.store.thread?.last.seq))
        try await b.until("read the thread") { b.store.thread?.isUnread == false && b.settled }
        #expect(b.store.me?.channels.first { $0.id == channel }?.unread == false)
        try await world.expectSameAsServer("after the posts and reads")

        try await channelRead(world, channel: channel, thread: thread)
        print("SessionLiveTests: walk: pages")
        try await pages(world, channel: channel, thread: thread)
        print("SessionLiveTests: walk: refusals")
        try await refusals(world, thread: thread)
        print("SessionLiveTests: walk: a channel and a member reaching Ada")
        try await reaching(world, channel: channel)
        print("SessionLiveTests: walk: restricted threads beyond the page held")
        try await restricted(world, channel: channel)
        try await world.expectSameAsServer("at the walk's end")
    }

    /// A thread's own computer on a server with no Incus (WIRE.md section 4i), as far as it can be provoked here: Start Computer is
    /// refused in the server's words to another member (403), for a thread the caller does not see (404), with a body (422), and to
    /// the owner in a channel no project is (409), by a request and by the store's own write, which says the refusal and made
    /// nothing; and the owner's read of a thread with no computer says so (409). Nothing here makes a computer, so no
    /// `computer.changed` is ever sent: a refused start writes nothing, and a server with no Incus has nothing to start, which is
    /// why the change and the `container_error` of a box with no Incus are not walked. V8 rule 16's stop, look and delete are
    /// refused alike: to another member (403), of a thread Bob does not see (404), to the owner of a thread with no computer (409),
    /// a delete with a field it does not take (422), and the store's stop says the server's words.
    @Test(.timeLimit(.minutes(5))) func aThreadsComputerIsRefusedInTheServersWords() async throws {
        let world = try await LiveWorld.make()
        defer { world.stop() }
        let (ada, bob) = (world.aDevice.client, world.bDevice.client)
        let channel = try await world.aDevice.createChannel(Live.name("computer")).id
        _ = try await world.aDevice.add(world.ids.b, to: channel)
        let mine = try await world.aDevice.startThread(in: channel, text: "a thread with no computer").id
        let hidden = try await ada.read(try .startThread(channel: channel, clientID: ClientID(), text: "Ada's alone", visibility: .restricted)).response.id
        let other = try await Live.refused("computer", "another member's start") { _ = try await bob.send(.startComputer(mine)) }
        #expect(other == Refusal(code: .known(.forbidden), message: "Only this thread's owner starts its computer."))
        let unseen = try await Live.refused("computer", "a start of a thread Bob does not see") { _ = try await bob.send(.startComputer(hidden)) }
        #expect(unseen.code == .known(.notFound))
        let bodied = Endpoint<ComputerAnswer>(.post, Route.thread(mine) + ["computer"], action: "start", body: Data(#"{"template":"v1"}"#.utf8))
        let field = try await Live.refused("computer", "a start with a body") { _ = try await ada.send(bodied) }
        #expect(field.code == .known(.invalidRequest))
        let none = try await Live.refused("computer", "the owner's start in a channel with no project") { _ = try await ada.send(.startComputer(mine)) }
        #expect(none == Refusal(code: .known(.conflict), message: "This channel has no Environment yet."))
        let read = try await Live.refused("computer", "the owner's read of a thread with no computer") { _ = try await ada.send(.threadComputer(mine)) }
        #expect(read == Refusal(code: .known(.conflict), message: "This thread has no computer yet: Start computer creates one."))

        let a = world.a
        a.store.startComputer(thread: mine)
        try await a.until("hear the store's start refused") { a.store.computerStarts[mine]?.failed != nil }
        let start = try #require(a.store.computerStarts[mine])
        #expect(start.failed == .refused(none) && !start.mayBeTaken, "the store's start says the server's words and made nothing")

        let otherStop = try await Live.refused("computer", "another member's stop") { _ = try await bob.send(.stopComputer(mine)) }
        #expect(otherStop == Refusal(code: .known(.forbidden), message: "Only this thread's owner stops its computer."))
        let otherDelete = try await Live.refused("computer", "another member's delete") { _ = try await bob.send(try .deleteComputer(mine, confirm: nil)) }
        #expect(otherDelete == Refusal(code: .known(.forbidden), message: "Only this thread's owner deletes its computer."))
        let otherLook = try await Live.refused("computer", "another member's look") { _ = try await bob.send(.computerHoldings(mine)) }
        #expect(otherLook == otherDelete)
        let unseenStop = try await Live.refused("computer", "a stop of a thread Bob does not see") { _ = try await bob.send(.stopComputer(hidden)) }
        #expect(unseenStop.code == .known(.notFound))
        let noStop = try await Live.refused("computer", "the owner's stop of a thread with no computer") { _ = try await ada.send(.stopComputer(mine)) }
        #expect(noStop == Refusal(code: .known(.conflict), message: "This thread has no computer to stop."))
        let noLook = try await Live.refused("computer", "the owner's look at a thread with no computer") { _ = try await ada.send(.computerHoldings(mine)) }
        let noDelete = Refusal(code: .known(.conflict), message: "This thread has no computer to delete.")
        #expect(noLook == noDelete)
        let deleted = try await Live.refused("computer", "the owner's delete of a thread with no computer") { _ = try await ada.send(try .deleteComputer(mine, confirm: "word")) }
        #expect(deleted == noDelete)
        let deleteBodied = Endpoint<ComputerAnswer>(.post, Route.thread(mine) + ["computer"], action: "delete", body: Data(#"{"force":true}"#.utf8))
        let deleteField = try await Live.refused("computer", "a delete with a field it does not take") { _ = try await ada.send(deleteBodied) }
        #expect(deleteField.code == .known(.invalidRequest))
        a.store.stopComputer(thread: mine)
        try await a.until("hear the store's stop refused") { a.store.computerEnds[mine]?.failed != nil }
        #expect(a.store.outcome(ofComputerEnd: mine) == .refused("This thread has no computer to stop."), "the store's stop says the server's words")
    }

    /// Ada's stream is cut, again and again, while Bob's other device posts and starts threads; she reads again and goes on, and
    /// then holds exactly what the server holds: nothing twice, nothing missing.
    @Test(.timeLimit(.minutes(10))) func aBrokenStreamIsMendedByReadingAgain() async throws {
        let world = try await LiveWorld.make()
        defer { world.stop() }
        let a = world.a
        let channel = try await world.aDevice.createChannel(Live.name("resume")).id
        _ = try await world.aDevice.add(world.ids.b, to: channel)
        let thread = try await world.aDevice.startThread(in: channel, text: "the thread that is cut").id
        try await a.until("hear the new channel") { a.store.me?.channels.contains { $0.id == channel } == true }
        a.store.open(channel: channel)
        a.store.open(thread: thread)
        try await a.until("hold the thread, writable") { a.store.writable && a.store.threads[channel] != nil }

        for round in 1 ... 4 {
            let bob = world.bDevice
            let writing = Task {
                for index in 1 ... 12 {
                    _ = try await bob.post("round \(round), post \(index)", in: thread)
                    if index % 5 == 0 { _ = try await bob.startThread(in: channel, text: "round \(round), thread \(index)") }
                }
            }
            try await a.until("hear Bob's first post of round \(round)") { a.store.messages.contains { $0.text == "round \(round), post 1" } }
            #expect(a.transport.cut() == 1, "one stream was open to cut")
            try await a.until("lose the stream") { a.store.connection == .reconnecting }
            if round.isMultiple(of: 2) { a.store.post("Ada, while cut, round \(round)") }
            try await writing.value
            a.store.reconnectNow()
            try await world.quiet([a])
            let found = try await world.differences(a)
            #expect(found.isEmpty, "after cut \(round), Ada's store differs from the server:\n\(LiveView.summary(found))")
        }
        let seqs = a.store.messages.map(\.seq)
        let first = try #require(seqs.first)
        #expect(seqs == Array(first ... first + seqs.count - 1) && seqs.last == a.store.thread?.last.seq, "the newest messages are held once each, in order, to the last")
    }

    /// Ada starts a thread and her stream is cut at once, before its answer or its event can come, again and again: each time she
    /// reads again, and then lists the thread she started (seed 6 of the differential run lost one so, at its operation 572, and
    /// this test 1 round in 60). 300 rounds, unless `SAIL_LIVE_ROUNDS` says otherwise: a loss as frequent as that one goes unseen
    /// in all 300 less than once in 150 runs ((59/60)^300 < 0.007).
    @Test(.timeLimit(.minutes(40))) func aThreadStartedAsTheStreamIsCutIsListed() async throws {
        let world = try await LiveWorld.make()
        defer { world.stop() }
        let a = world.a
        let channel = try await world.aDevice.createChannel(Live.name("cut")).id
        try await a.until("hear the new channel") { a.store.me?.channels.contains { $0.id == channel } == true }
        a.store.open(channel: channel)
        try await a.until("hold the channel") { a.store.threads[channel] != nil && a.settled }
        var lost: [String] = []
        for round in 1 ... (Live.environment["SAIL_LIVE_ROUNDS"].flatMap(Int.init) ?? 300) {
            let started = try #require(a.store.startThread(in: channel, text: "started as the stream is cut, \(round)"))
            for _ in 0 ..< round % 4 { await Task.yield() }
            #expect(a.transport.cut() == 1)
            try await a.until("lose the stream") { a.store.connection == .reconnecting }
            a.store.reconnectNow()
            try await world.quiet([a])
            if a.store.threads[channel]?.contains(where: { $0.clientID == started }) != true {
                lost.append("round \(round) (\(round % 4) yields): \(started.rawValue)")
            }
            let found = try await world.differences(a)
            #expect(found.isEmpty, "round \(round): Ada's store differs from the server:\n\(LiveView.summary(found))")
        }
        #expect(lost.isEmpty, "threads Ada started and does not list: \(lost)")
    }

    /// Ada puts threads on her board, a page of three at a time, Bob's other device claims one and is refused a second claim in the
    /// server's words, Ada takes it over and closes it, claims another and gives it back, and her stream breaks while she holds the
    /// second page: her board hears each change by `task.changed` alone, reads again from its first page, and matches the server.
    /// Each step is waited for a minute at most, and one that never comes fails naming itself, with her board beside the server's.
    @Test(.timeLimit(.minutes(10))) func aBoardIsKeptTrueByTheTasksEvents() async throws {
        let world = try await LiveWorld.make()
        defer { world.stop() }
        let a = world.a
        let channel = try await world.aDevice.createChannel(Live.name("board")).id
        _ = try await world.aDevice.add(world.ids.b, to: channel)
        var tasks: [String] = []
        for index in 1 ... 5 { tasks.append(try await world.aDevice.startThread(in: channel, text: "task \(index)").id) }
        let task = { (id: String) in a.store.board?.cards.first { $0.thread.id == id }?.thread.task }
        try await world.step(a, "hear the board's channel") { a.store.me?.channels.contains { $0.id == channel } == true }
        a.store.open(channel: channel)
        a.store.open(board: .channel(channel))
        try await world.step(a, "hold the empty board") { a.store.board?.isRead == true && a.settled }
        for id in tasks {
            a.store.change(task: id, TaskChange(waitsFor: id == tasks[1] ? [tasks[0]] : nil))
            try await world.step(a, "put \(id) on the board") { task(id) != nil && a.settled }
        }
        a.store.closeBoard()
        a.store.open(board: .channel(channel))
        try await world.step(a, "read the board's first page") { a.store.board?.isRead == true && a.settled }
        #expect(a.store.board?.cards.count == min(5, Live.boardPage) && a.store.board?.more == (Live.boardPage < 5))
        while a.store.board?.more == true {
            let held = a.store.board?.cards.count ?? 0
            a.store.moreCards()
            try await world.step(a, "read the board's page after \(held) cards") { (a.store.board?.cards.count ?? 0) > held && a.settled }
        }
        #expect(a.store.board?.cards.map(\.thread.id) == tasks.reversed(), "all ready, the last put first")
        _ = try await world.bDevice.client.send(try .claimTask(tasks[0], clientID: ClientID()))
        try await world.step(a, "hear Bob's claim") { task(tasks[0])?.claimant == world.ids.b }
        await #expect(throws: SailError.refused(Refusal(code: .known(.conflict), message: "Bob holds this task."))) {
            _ = try await world.bDevice.client.send(try .claimTask(tasks[0], clientID: ClientID()))
        }
        a.store.takeOver(task: tasks[0])
        try await world.step(a, "take it over") { task(tasks[0])?.claimant == world.ids.a && a.settled }
        a.store.change(task: tasks[0], TaskChange(stage: .done))
        try await world.step(a, "unblock the second") {
            task(tasks[0])?.stage == .known(.done) && a.store.board?.cards.first { $0.thread.id == tasks[1] }?.blockedBy == [] && a.settled
        }
        a.store.claim(task: tasks[2])
        try await world.step(a, "claim the third") { task(tasks[2])?.claimant == world.ids.a && a.settled }
        #expect(a.store.board?.cards.map(\.thread.id) == [tasks[4], tasks[3], tasks[1], tasks[2], tasks[0]], "ready, then in progress, then done")
        try await world.expectSameAsServer("after the board's writes")
        #expect(a.transport.cut() == 1)
        try await world.step(a, "lose the stream") { a.store.connection == .reconnecting }
        a.store.reconnectNow()
        try await world.step(a, "read the board again") { a.store.board?.isRead == true && a.settled }
        a.store.release(task: tasks[2])
        try await world.step(a, "give it back") { task(tasks[2]) != nil && task(tasks[2])?.claimant == nil && a.settled }
        try await world.expectSameAsServer("after the board was read again and the claim given back")
    }

    /// Bob's other device mentions Ada in a thread of a channel of theirs: her count of open items rises by the stream alone, her inbox
    /// closed; she opens it, snoozes the mention to the next reply, Bob's reply opens it again, and she marks it done. Her inbox and
    /// both counts match the server at each step; Bob, asked nothing, keeps his.
    @Test(.timeLimit(.minutes(10))) func anInboxIsKeptTrueByItsEvents() async throws {
        let world = try await LiveWorld.make()
        defer { world.stop() }
        let (a, b) = (world.a, world.b)
        let channel = try await world.aDevice.createChannel(Live.name("inbox")).id
        _ = try await world.aDevice.add(world.ids.b, to: channel)
        let thread = try await world.bDevice.startThread(in: channel, text: "Bob starts a thread").id
        try await world.step(a, "hear the inbox's channel") { a.store.me?.channels.contains { $0.id == channel } == true && a.settled }
        let (open, bobs) = (try #require(a.store.me?.inboxOpen), b.store.me?.inboxOpen)
        let sent = a.transport.sent.count
        _ = try await world.bDevice.post("Ada, have a look.", in: thread, mentioning: [world.ids.a])
        try await world.step(a, "count the mention, her inbox closed") { a.store.me?.inboxOpen == open + 1 }
        #expect(a.store.inbox == nil && a.gets(since: sent).isEmpty, "the count rose by the stream alone")
        try await world.expectSameAsServer("after the mention")

        a.store.openInbox()
        try await world.step(a, "hold her inbox") { a.store.inbox?.isRead == true && a.settled }
        let mention = try #require(a.store.inbox?.items.first { $0.threadID == thread })
        #expect(mention.kind == .known(.mention) && mention.channelID == channel && mention.state == .known(.open) && mention.message != nil)
        let state = { a.store.inbox?.items.first { $0.id == mention.id }?.state }
        a.store.snooze(item: mention.id, until: .nextReply)
        try await world.step(a, "snooze it to the next reply") { state() == .known(.snoozed) && a.store.me?.inboxOpen == open && a.settled }
        try await world.expectSameAsServer("after the snooze")

        _ = try await world.bDevice.post("A reply.", in: thread)
        try await world.step(a, "hear the reply open it again") { state() == .known(.open) && a.store.me?.inboxOpen == open + 1 }
        try await world.expectSameAsServer("after the reply")

        a.store.done(item: mention.id)
        try await world.step(a, "mark it done") { state() == nil && a.store.me?.inboxOpen == open && a.settled }
        try await world.expectSameAsServer("after it was marked done")
        #expect(b.store.me?.inboxOpen == bobs, "Bob was asked nothing")
    }

    /// Ada makes a channel, which has no Environment, and sets it up over the tag of the one she read; Bob's app, holding it open,
    /// hears it set up by `environment.changed` alone and matches a fresh read. Ada changes its size; a change sent again over the tag
    /// she set it up with is stale, and carries the Environment as it is now, which Bob's app holds too. Dan, granted no project, reads
    /// it once added, by membership alone (rule 5). A server with no container engine (the VM's darwin build) says its template is
    /// unavailable. Each step is waited for a minute at most.
    @Test(.timeLimit(.minutes(10))) func anEnvironmentIsSetUpChangedAndKeptTrueByItsEvents() async throws {
        let world = try await LiveWorld.make()
        defer { world.stop() }
        let (a, b) = (world.a, world.b)
        let channel = try await world.aDevice.createChannel(Live.name("environment")).id
        _ = try await world.aDevice.add(world.ids.b, to: channel)
        let read = { (app: LiveApp) in app.store.environment?.environment }
        let outcome = { a.store.environmentWrite?.outcome }
        for app in [a, b] {
            try await world.step(app, "hear the Environment's channel") { app.store.me?.channels.contains { $0.id == channel } == true && app.settled }
            app.store.open(environment: channel)
            try await world.step(app, "read the Environment") { app.store.environment?.isRead == true && app.settled }
        }
        let bare = try #require(read(a))
        #expect(!bare.setUp && bare.repositories.isEmpty && bare.computer == nil && bare.template == nil && bare.may?.setUp == true, "Ada may set it up")

        a.store.change(environment: channel, EnvironmentChange(repositories: [], computer: .init(cpu: 2, memory: "4GB", disk: "30GB")), tag: bare.tag)
        try await world.step(a, "set it up") { outcome() != nil && outcome() != .underWay && a.settled }
        guard case let .changed(made)? = outcome() else { throw LiveStuck(description: "Set Up came to \(String(describing: outcome()))") }
        a.store.settleEnvironmentWrite()
        #expect(made.setUp && made.computer == .init(cpu: 2, memory: "4GB", disk: "30GB") && made.tag != bare.tag)
        let adas = try await Live.client("A_VIEW").read(.environment(channel: channel)).response
        #expect(
            try Live.withoutTemplate(adas) == Live.withoutTemplate(made),
            "a read right after Set Up agrees with its answer but in the template, which the answer may not have read yet")
        try await world.step(a, "hear its template read") { read(a)?.template != nil && a.settled }
        try await world.step(b, "hear it set up and its template read") { read(b)?.setUp == true && read(b)?.template != nil && b.settled }
        let set = try await Live.client("B_VIEW").read(.environment(channel: channel)).response
        #expect(set.template?.state == .known(.unavailable), "the VM's server has no container engine")
        #expect(set.may == .init(change: true, setUp: false), "what Bob may do now it is set up, read again as it flipped")
        try await world.step(b, "match a fresh read once set up") { read(b) == set }
        let adasNow = try await Live.client("A_VIEW").read(.environment(channel: channel)).response
        try await world.step(a, "match a fresh read once set up") { read(a) == adasNow }

        a.store.change(environment: channel, EnvironmentChange(computer: .init(cpu: 4, memory: "8GB", disk: "50GB")), tag: made.tag)
        try await world.step(a, "change its size") { outcome() != nil && outcome() != .underWay && a.settled }
        guard case let .changed(sized)? = outcome() else { throw LiveStuck(description: "the change came to \(String(describing: outcome()))") }
        a.store.settleEnvironmentWrite()
        #expect(sized.computer?.cpu == 4 && sized.tag != made.tag)
        try await world.step(b, "hear the new size applied") { read(b)?.computer == .init(cpu: 4, memory: "8GB", disk: "50GB") && b.settled }

        a.store.change(environment: channel, EnvironmentChange(computer: .init(cpu: 8, memory: "16GB", disk: "100GB")), tag: made.tag)
        try await world.step(a, "be told it changed since") { outcome() != nil && outcome() != .underWay && a.settled }
        guard case let .stale(theirs)? = outcome() else { throw LiveStuck(description: "the stale change came to \(String(describing: outcome()))") }
        a.store.settleEnvironmentWrite()
        let now = try await Live.client("A_VIEW").read(.environment(channel: channel)).response
        #expect(theirs == now && theirs.computer?.cpu == 4 && theirs.changed?.by == world.ids.a)
        try await world.step(b, "match a fresh read once changed") { read(b) == now }

        let dan = try Live.client("D_VIEW")
        let danID = try await dan.read(.me).response.person.id
        _ = try await world.aDevice.add(danID, to: channel)
        let scoped = try await dan.read(.environment(channel: channel)).response
        #expect(try Live.without("may", scoped) == Live.without("may", now), "a member granted no project reads it by membership (rule 5)")
        #expect(scoped.may == .init(change: false, setUp: false), "and may change nothing of it (rule 1)")
    }

    /// A channel's template from the channel (WIRE.md section 4l) on a server with no container engine (the VM's darwin build), as
    /// far as it can be provoked there. No one builds and edits the template of a channel not set up. Once Ada sets it up, Erin,
    /// an admin and a member, reads that she builds and edits it, and Ada and Bob, members who are no admins, that they do not;
    /// Bob is refused every verb and the terminal's ticket in the server's words (403), Carol, no member, as of a channel she
    /// does not see (404), and Erin for the engine the server does not have, the first refusal the wire's order reaches for her.
    /// Ada's store says its own ask refused in the same words. A refused verb writes nothing and tells nothing: both apps, which
    /// hold the Environment open throughout, still match a fresh read.
    @Test(.timeLimit(.minutes(10))) func aChannelsTemplateIsAskedOfAServerThatBuildsNoneAndRefusedInWords() async throws {
        let world = try await LiveWorld.make()
        defer { world.stop() }
        let (a, b) = (world.a, world.b)
        let (bob, carol, erin) = (world.bDevice.client, world.carol.client, try Live.client("ADMIN"))
        let erinID = try await erin.read(.me).response.person.id
        let channel = try await world.aDevice.createChannel(Live.name("template")).id
        _ = try await world.aDevice.add(world.ids.b, to: channel)
        _ = try await world.aDevice.add(erinID, to: channel)
        let read = { (app: LiveApp) in app.store.environment?.environment }
        for app in [a, b] {
            try await world.step(app, "hear the template's channel") { app.store.me?.channels.contains { $0.id == channel } == true && app.settled }
            app.store.open(environment: channel)
            try await world.step(app, "read the Environment") { app.store.environment?.isRead == true && app.settled }
        }
        /// Each verb of the template and its terminal's ticket, as `client` asks them, by name.
        func asks(_ client: SailClient) -> [(String, @MainActor () async throws -> Void)] {
            [
                ("build", { _ = try await client.send(try .template(.build, channel: channel)) }),
                ("edit", { _ = try await client.send(try .template(.edit, channel: channel)) }),
                ("save", { _ = try await client.send(try .template(.save(note: "Added the linters."), channel: channel)) }),
                ("discard", { _ = try await client.send(try .template(.discard, channel: channel)) }),
                ("take-over", { _ = try await client.send(try .template(.takeOver(from: erinID), channel: channel)) }),
                ("terminal ticket", { _ = try await client.send(try .templateTerminalTicket(channel: channel)) }),
            ]
        }

        let bare = try #require(read(a))
        let erins = try await erin.read(.environment(channel: channel)).response
        #expect(!bare.setUp && bare.may?.template == false && !erins.setUp && erins.may?.template == false, "no one builds the template of a channel not set up")
        let unset = try await Live.refused("template", "an admin's build in a channel not set up") { _ = try await erin.send(try .template(.build, channel: channel)) }
        #expect(unset.code == .known(.conflict) && unset.message == "This channel has no Environment yet.")

        _ = try await world.aDevice.client.send(try .changeEnvironment(channel: channel, EnvironmentChange(repositories: [], computer: .init(cpu: 2, memory: "4GB", disk: "30GB")), tag: bare.tag))
        for app in [a, b] {
            try await world.step(app, "hear it set up and its template read") { read(app)?.setUp == true && read(app)?.template != nil && app.settled }
        }
        let set = try await erin.read(.environment(channel: channel)).response
        #expect(set.setUp && set.template?.state == .known(.unavailable) && set.may?.template == true, "an admin who is a member builds and edits it")
        #expect(set.templateOffers(me: erinID) == .none, "and is offered nothing of a template the server cannot build")
        for (name, view) in [("Ada", "A_VIEW"), ("Bob", "B_VIEW")] {
            let theirs = try await Live.client(view).read(.environment(channel: channel)).response
            #expect(theirs.may?.template == false && theirs.template?.state == .known(.unavailable), "\(name), a member who is no admin, does not")
        }

        for (name, ask) in asks(bob) {
            let refusal = try await Live.refused("template", "a member's \(name)", ask)
            #expect(refusal.code == .known(.forbidden) && refusal.message == "Only an admin who is a member of this channel builds and edits its template.", "\(name)")
        }
        for (name, ask) in asks(carol) {
            let refusal = try await Live.refused("template", "\(name) by one who is no member", ask)
            #expect(refusal.code == .known(.notFound), "\(name)")
        }
        for (name, ask) in asks(erin) {
            let refusal = try await Live.refused("template", "an admin's \(name)", ask)
            let said = name == "terminal ticket"
                ? Refusal(code: .known(.conflict), message: "This channel's template has no edit open: Edit opens one.")
                : Refusal(code: .known(.containerError), message: "This server has no container engine, so it builds no templates.")
            #expect(refusal.code == said.code && refusal.message == said.message, "\(name)")
        }

        a.store.ask(template: channel, .edit)
        try await world.step(a, "hear the store's ask refused") { a.store.templateWrite?.outcome != .underWay && a.settled }
        let said = Refusal(code: .known(.forbidden), message: "Only an admin who is a member of this channel builds and edits its template.")
        #expect(a.store.templateWrite?.outcome == .refused(.refused(said)), "the store's ask says the server's words and began nothing")
        a.store.settleTemplateWrite()

        try await world.quiet()
        for (app, view) in [(a, "A_VIEW"), (b, "B_VIEW")] {
            let fresh = try await Live.client(view).read(.environment(channel: channel)).response
            #expect(read(app) == fresh, "\(app.name)'s Environment matches a fresh read: no refused verb told anything")
        }
    }

    /// The differential check: a seeded random run of both apps, their other devices and Carol, set beside the server at quiet
    /// points (``LiveRun``).
    /// Its bound is long enough for a run of a few thousand operations.
    @Test(.timeLimit(.minutes(120))) func theStoresMatchTheServerThroughASeededRandomRun() async throws {
        let seed = Live.environment["SAIL_LIVE_SEED"].flatMap(UInt64.init) ?? UInt64.random(in: 1 ... 999_999)
        let operations = Live.environment["SAIL_LIVE_OPS"].flatMap(Int.init) ?? 300
        print("SessionLiveTests: the differential run's seed is \(seed), \(operations) operations (SAIL_LIVE_SEED=\(seed) SAIL_LIVE_OPS=\(operations) replays it)")
        let world = try await LiveWorld.make()
        defer { world.stop() }
        let run = try await LiveRun(world, seed: seed)
        try await run.go(operations)
        print("SessionLiveTests: seed \(seed): \(run.summary)")
    }

    /// Ada reads the channel after Bob's device posts, then hears a post whose preview is cut: each is set beside the server alone.
    private func channelRead(_ world: LiveWorld, channel: String, thread: String) async throws {
        let a = world.a
        print("SessionLiveTests: walk: a channel read")
        let posted = try await world.bDevice.post("Bob, unread to Ada", in: thread)
        try await a.until("hear Bob's device") { a.store.messages.last?.seq == posted.message.seq }
        #expect(a.store.me?.channels.first { $0.id == channel }?.unread == true && a.store.thread?.isUnread == true)
        a.store.read(channel: channel, upTo: try #require(a.store.cursor))
        try await a.until("show the channel read") { a.store.me?.channels.first { $0.id == channel }?.unread == false && a.settled }
        print("SessionLiveTests: after Ada read the channel: her thread's mark \(a.store.thread?.lastReadSeq ?? -1), last \(a.store.thread?.last.seq ?? -1)")
        try await world.expectSameAsServer("after Ada read the channel up to her cursor")
        print("SessionLiveTests: walk: a channel read up to a new thread's own thread.added, five times")
        let started = try await world.bDevice.startThread(in: channel, text: "Bob starts a thread")
        let added = Cursor(try #require(started.activity) - 1)
        try await a.until("hear Bob's thread and its first message") { a.store.threads[channel]?.first { $0.id == started.id }?.activity == started.activity && a.settled }
        let before = a.transport.sent.count
        for _ in 1 ... 5 {
            a.store.read(channel: channel, upTo: added)
            try await a.until("hold the channel read") { a.settled }
        }
        let reads = a.gets(since: before)
        print("SessionLiveTests: five channel reads up to \(added.value) asked \(reads.count) GETs: \(reads)")
        #expect(reads == ["GET /v1/threads/\(started.id)"], "the thread active past the cursor is read once for its mark, however often the cursor is told")
        try await world.expectSameAsServer("after Ada read the channel up to a thread.added's own event, five times")
        print("SessionLiveTests: walk: a preview cut")
        let long = String(repeating: "👩‍👩‍👧 ", count: 100)
        _ = try await world.bDevice.post(long, in: thread)
        try await a.until("hear the long post") { a.store.messages.last?.text == long }
        try await world.expectSameAsServer("after a post of 100 families of three, 700 scalars")
    }

    /// Message pages and thread pages: Bob's device posts and starts past a page; Ada opens the thread again and reads its older
    /// page, and a fresh app of hers reads the channel's next page.
    private func pages(_ world: LiveWorld, channel: String, thread: String) async throws {
        let a = world.a
        for index in 1 ... 60 { _ = try await world.bDevice.post("page filler \(index)", in: thread) }
        for index in 1 ... 55 { _ = try await world.bDevice.startThread(in: channel, text: "thread filler \(index)") }
        try await world.quiet()
        a.store.closeThread()
        a.store.open(thread: thread)
        let last = try await world.aDevice.client.read(.thread(thread)).response.last.seq
        try await a.until("hold the newest page") { a.store.writable && a.store.messages.first?.seq == last - SessionStore.page + 1 }
        a.store.older()
        try await a.until("hold every message") { a.store.messages.first?.seq == 1 && a.settled }
        #expect(a.store.messages.map(\.seq) == Array(1 ... last))

        let fresh = try LiveApp("Ada, on a fresh launch", token: "A")
        defer { fresh.store.stop() }
        fresh.store.start()
        try await fresh.until("live") { fresh.store.connection == .live }
        fresh.store.open(channel: channel)
        try await fresh.until("hold the first page of threads") { fresh.store.threads[channel]?.count == SessionStore.page && fresh.settled }
        let oldest = try #require(try await world.aDevice.client.read(.threads(channel: channel, limit: 100)).response.threads.last)
        _ = try await world.bDevice.post("the oldest thread moves up", in: oldest.id)
        try await world.quiet([fresh])
        #expect(fresh.store.threads[channel]?.first?.id == oldest.id, "a thread beyond the first page that a message moves up is listed at the top")
        fresh.store.more(channel: channel)
        let all = try await world.aDevice.client.read(.threads(channel: channel, limit: 100)).response.threads.count
        try await fresh.until("read the last page") { fresh.store.next[channel] == nil && fresh.settled }
        #expect(fresh.store.threads[channel]?.count == all, "every thread is listed once the last page is read")
        let view = try await LiveView.read(for: fresh.store, with: try Live.client("A_VIEW"))
        let found = LiveView.differences(fresh.store, view)
        #expect(found.isEmpty, "a fresh app after its next page differs from the server:\n\(LiveView.summary(found))")
    }

    /// A post sent again under its client id with another body, and one too long: each is kept, failed, in the server's words.
    private func refusals(_ world: LiveWorld, thread: String) async throws {
        let a = world.a
        let reused = ClientID()
        _ = try await world.aDevice.post("the first body", in: thread, clientID: reused)
        a.store.pending.append(SessionStore.Outgoing(clientID: reused, text: "another body", into: .thread(thread, when: .now), sent: .zero, failed: .unreachable("staged by the test")))
        a.store.retry(reused)
        try await a.until("hear the reused client id answered") { a.store.pending.first { $0.clientID == reused }.map { $0.failed != nil } ?? true }
        let refusal = try #require(a.store.pending.first { $0.clientID == reused }?.failed)
        guard case let .refused(words) = refusal else { throw LiveStuck(description: "the reused client id failed as \(refusal), not refused") }
        print("SessionLiveTests: the server refused a reused client id with: \(words.code) '\(words.message)'")
        #expect(!words.message.isEmpty && refusal.description == words.message, "the refusal is said in the server's words")

        let long = try #require(a.store.post(String(repeating: "x", count: 16_001)))
        try await a.until("hear the long post answered") { a.store.pending.first { $0.clientID == long }.map { $0.failed != nil } ?? true }
        let tooLong = try #require(a.store.pending.first { $0.clientID == long }?.failed)
        print("SessionLiveTests: the server refused a post of 16,001 characters with: \(tooLong)")
        #expect({ if case .refused = tooLong { true } else { false } }(), "a post too long is refused, not lost: \(tooLong)")
        a.store.discard(reused)
        a.store.discard(long)
        #expect(a.store.pending.isEmpty)
    }

    /// A channel Bob makes with Ada in it, and Carol added to the walk channel, reach Ada by the stream. No route renames a channel or
    /// changes it for everyone, so no shared `channel.changed` can be made.
    private func reaching(_ world: LiveWorld, channel: String) async throws {
        let a = world.a
        let made = try await world.bDevice.createChannel(Live.name("bobs"))
        _ = try await world.bDevice.add(world.ids.a, to: made.id)
        try await a.until("hear Bob's channel") { a.store.me?.channels.contains { $0.id == made.id && $0.name == made.name } == true }
        _ = try await world.bDevice.add(world.ids.c, to: channel)
        try await a.until("hear Carol join the walk channel") { a.store.members[channel]?.contains { $0.id == world.ids.c } == true }
    }

    /// Two restricted threads of Bob's beyond the page a fresh app of Ada's holds: one she takes part in, which Carol being added
    /// to moves up, and one she is then added to. Each is listed once at the top, and her store is the server's.
    private func restricted(_ world: LiveWorld, channel: String) async throws {
        let bob = world.bDevice.client
        let theirs = try await bob.read(try .startThread(channel: channel, clientID: ClientID(), text: "restricted, Ada in it", visibility: .restricted)).response.id
        _ = try await bob.read(try .addParticipant(world.ids.a, thread: theirs))
        let bobs = try await bob.read(try .startThread(channel: channel, clientID: ClientID(), text: "restricted, Bob's alone", visibility: .restricted)).response.id
        for index in 1 ... SessionStore.page { _ = try await world.bDevice.startThread(in: channel, text: "restricted filler \(index)") }
        let fresh = try LiveApp("Ada, on a fresh launch", token: "A")
        defer { fresh.store.stop() }
        fresh.store.start()
        try await fresh.until("live") { fresh.store.connection == .live }
        fresh.store.open(channel: channel)
        try await fresh.until("hold the first page of threads") { fresh.store.threads[channel]?.count == SessionStore.page && fresh.settled }
        #expect(fresh.store.threads[channel]?.contains { [theirs, bobs].contains($0.id) } == false, "both restricted threads are beyond the page held")
        for (thread, person, what) in [(theirs, world.ids.c, "a thread Ada takes part in, Carol added to it"), (bobs, world.ids.a, "a thread Ada is added to")] {
            _ = try await bob.read(try .addParticipant(person, thread: thread))
            try await world.quiet([fresh])
            #expect(fresh.store.threads[channel]?.first?.id == thread && fresh.store.threads[channel]?.filter { $0.id == thread }.count == 1, "\(what) is listed once, at the top")
            let found = LiveView.differences(fresh.store, try await LiveView.read(for: fresh.store, with: try Live.client("A_VIEW")))
            #expect(found.isEmpty, "after \(what), a fresh app differs from the server:\n\(LiveView.summary(found))")
        }
    }
}
