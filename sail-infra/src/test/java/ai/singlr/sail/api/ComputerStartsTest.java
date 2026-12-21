/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.access.Refusal;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BusyBoxes;
import ai.singlr.sail.engine.LiveStream;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.net.InetSocketAddress;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.function.Function;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * A thread's computer begun by its owner, made off the request as them (rules 6 and 7), and every
 * refusal of {@code POST /v1/threads/{t}/computer:start} in its order and words.
 */
class ComputerStartsTest {

  private static final String INIT =
      ChatBench.line("04b-set-permission-mode-and-background-task", 148);
  private static final String ENDS = ChatBench.line("02b-relay-stdio", 138);

  @TempDir Path dir;
  private ThreadBench bench;
  private ThreadHttp http;

  @BeforeEach
  void setUp() throws Exception {
    bench = new ThreadBench(dir);
    http = new ThreadHttp(bench);
  }

  @AfterEach
  void tearDown() {
    http.close();
    bench.close();
  }

  /**
   * The owner's start answers {@code 202} at once, the computer starting, with the cursor of its
   * event; the make runs after, as the owner, and the thread is told it runs. Asked again while it
   * starts or runs: {@code 200}, the same shape, nothing written.
   */
  @Test
  void theOwnersStartAnswersAtOnceAndTheMakeRunsAfterAsTheOwner() throws Exception {
    var thread = plainThread(bench.samId, "th-s1");
    var tom = bench.openStream(bench.tomId);
    bench.drain(tom);
    bench.executor.hold();

    var started = start(thread, "sam");

    assertEquals(202, started.statusCode(), started.body());
    var since = DateTimeUtils.format(DateTimeUtils.now());
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "thread_id",
            thread,
            "computer",
            Map.of("kind", "workspace", "state", "starting", "since", since)),
        YamlUtil.parseMap(started.body()));
    assertEquals(
        Optional.of(Long.toString(bench.stores.streamLog().position())),
        started.headers().firstValue("Seq"));
    assertEquals(List.of(), bench.computers.broughtUp, "nothing is made inside the request");
    var events = bench.stores.streamLog().position();
    var again = start(thread, "sam");
    assertEquals(200, again.statusCode());
    assertEquals(
        YamlUtil.parseMap(started.body()).get("computer"),
        YamlUtil.parseMap(again.body()).get("computer"));
    assertEquals(events, bench.stores.streamLog().position(), "nothing written");

    bench.executor.release();
    bench.executor.quiesce();

    var name = ThreadBench.computerOf(thread);
    assertEquals(
        List.of(
            new FakeComputers.BroughtUp(
                new ComputerMaker.Place("acme", name), thread, false, "sam")),
        bench.computers.broughtUp);
    var changed = computerEvents(bench.drain(tom), thread);
    assertEquals(
        List.of(
            Map.of("kind", "workspace", "state", "starting", "since", since),
            Map.of(
                "kind", "workspace", "state", "running", "template_version", "v1", "since", since)),
        changed);
    var running = start(thread, "sam");
    assertEquals(200, running.statusCode());
    assertEquals("running", computerOf(running).get("state"));
  }

  /** Each refusal, in the order the contract gives them, in its words; none writes anything. */
  @Test
  void everyRefusalOfAStartInItsOrderAndWords() throws Exception {
    var thread = plainThread(bench.samId, "th-s2");
    var restricted =
        bench
            .stores
            .threads()
            .createThread(
                bench.samId,
                bench.acmeChannel.id(),
                "th-s2r",
                "Mine",
                "Hi",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value()
            .id();
    var unset = bench.stores.channels().createChannel(bench.samId, "c-unset", "acme2").value();
    var inUnset =
        bench
            .stores
            .threads()
            .createThread(
                bench.samId,
                unset.id(),
                "th-unset",
                "U",
                "Hi",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    bench.stores.channels().addMember(bench.samId, bench.acmeChannel.id(), bench.adaId);
    var events = bench.stores.streamLog().position();

    assertRefused(
        404, "Thread not found.", start(restricted, "tom"), "a thread tom does not see is none");
    assertRefused(403, "Only this thread's owner starts its computer.", start(thread, "tom"), "");
    assertRefused(
        403, "Only this thread's owner starts its computer.", start(thread, "ada"), "nor an admin");
    var withBody =
        http.send(
            "POST",
            "/v1/threads/" + thread + "/computer:start",
            http.tokenFor("sam"),
            Map.of("client_id", "c1"));
    assertEquals(422, withBody.statusCode());
    var withQuery =
        http.send(
            "POST", "/v1/threads/" + thread + "/computer:start?x=1", http.tokenFor("sam"), null);
    assertEquals(422, withQuery.statusCode());

    bench.computers.projects.remove("acme");
    assertRefused(409, "This channel has no Environment yet.", start(thread, "sam"), "");
    bench.computers.projects.add("acme");
    assertRefused(
        409,
        "This channel has no Environment yet.",
        start(inUnset, "sam"),
        "a channel linked to no project has none, whatever project shares its name");
    bench.computers.readiness = new ComputerMaker.Unavailable("This box has no ZFS pool.");
    var unavailable = start(thread, "sam");
    assertRefused(500, "This box has no ZFS pool.", unavailable, "");
    assertEquals("container_error", errorOf(unavailable).get("code"));
    bench.computers.readiness = new ComputerMaker.NoTemplate();
    assertRefused(
        409,
        "This channel's template has no version yet: an admin builds it in Environment.",
        start(thread, "sam"),
        "");
    bench.computers.readiness = new ComputerMaker.Ready("v1");
    assertEquals(events, bench.stores.streamLog().position(), "no refusal writes");

    for (var i = 0; i < ComputerRules.RUNNING_CAP; i++) {
      assertEquals(202, start(plainThread(bench.samId, "th-cap-" + i), "sam").statusCode());
    }
    assertRefused(
        409,
        "You have 4 computers running, in \u201cT th-cap-0\u201d, \u201cT th-cap-1\u201d, \u201cT"
            + " th-cap-2\u201d and \u201cT th-cap-3\u201d. Stop one in its thread first.",
        start(thread, "sam"),
        "rule 13 as V8 rule 16 has it: their own threads named by title, and where to stop one");
  }

  /**
   * Rule 5: a member of the channel whose scope names only other projects is given a thread
   * computer there, membership being the grant; once they are no member, the thread is none of
   * theirs.
   */
  @Test
  void aMemberScopedToOtherProjectsIsGivenAComputerInTheChannelByMembership() throws Exception {
    bench.chat.fdes.restrict("tom");
    bench.chat.fdes.grant("tom", "beta");
    var thread = plainThread(bench.tomId, "th-scoped");

    assertEquals(202, start(thread, "tom").statusCode());
    bench.stores.channels().removeMember(bench.tomId, bench.acmeChannel.id(), bench.tomId);
    assertRefused(404, "Thread not found.", start(thread, "tom"), "no member, no thread");
  }

  /**
   * A workspace its owner's thread shares from before (rule 9) in a project that is not the
   * channel's Environment is decided by the project's scope alone: membership grants only the
   * channel's own project.
   */
  @Test
  void aSharedWorkspaceOfAnotherProjectIsDecidedByScopeNotMembership() {
    var thread = plainThread(bench.tomId, "th-zeta");
    bench.chat.db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " VALUES (?1, 'zeta', 'tom', 'stopped', 1, 0)",
        thread);
    bench.computers.projects.add("zeta");
    var scoped =
        starts(
            id ->
                Optional.of(
                    new Actor("tom", Role.MEMBER, Actor.Lane.API)
                        .withScope(ProjectScope.of(List.of("acme")))));

    assertEquals(
        Optional.of(new ComputerRefusal.NoEnvironment()),
        scoped.forTurn(thread, bench.tomId),
        "a project outside the scope, reached by no channel's Environment, is not found");
  }

  /**
   * A workspace its owner's thread shares from before (rule 9), even of the channel's own project,
   * is decided by the project's scope alone, as before V5: membership grants a thread's own
   * computer, not an older workspace.
   */
  @Test
  void aSharedWorkspaceOfTheChannelsProjectIsStillDecidedByScope() {
    var thread = plainThread(bench.tomId, "th-shared");
    bench.chat.db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " VALUES (?1, 'acme', 'tom', 'stopped', 1, 0)",
        thread);
    var scoped =
        starts(
            id ->
                Optional.of(
                    new Actor("tom", Role.MEMBER, Actor.Lane.API)
                        .withScope(ProjectScope.of(List.of("beta")))));

    assertEquals(
        Optional.of(new ComputerRefusal.NoEnvironment()), scoped.forTurn(thread, bench.tomId));
  }

  /** A channel whose name leaves a thread's computer no name Incus takes is refused in words. */
  @Test
  void aChannelNameTooLongForAComputerIsRefused() throws Exception {
    var name = "a".repeat(53);
    var channel = bench.stores.channels().createChannel(bench.samId, "c-long", name).value();
    bench.stores.environments().link(channel.id(), name);
    bench.computers.projects.add(name);
    var thread =
        bench
            .stores
            .threads()
            .createThread(
                bench.samId,
                channel.id(),
                "th-long",
                "Long",
                "Hi",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();

    assertRefused(
        409,
        "This channel's name is too long for a thread's computer: Incus names an instance in at"
            + " most 63 characters.",
        start(thread, "sam"),
        "");
  }

  /**
   * A make that fails is failed with why, for its owner alone, and Sail's one note in the thread; a
   * start again makes it again.
   */
  @Test
  void aFailedMakeIsSaidOnceAndTheReasonToTheOwnerAlone() throws Exception {
    var thread = plainThread(bench.samId, "th-s3");
    bench.computers.failure = new IllegalArgumentException("The pool tank is full.");
    var tom = bench.openStream(bench.tomId);
    bench.drain(tom);

    assertEquals(202, start(thread, "sam").statusCode());
    bench.executor.quiesce();

    var delivered = bench.drain(tom);
    var failed = computerEvents(delivered, thread).getLast();
    assertEquals("failed", failed.get("state"));
    assertFalse(failed.toString().contains("full"), "the reason is never in the shared event");
    var notes =
        bench.messages(bench.tomId, thread).stream()
            .filter(message -> message.kind() == ThreadMessages.MessageKind.NOTE)
            .toList();
    assertEquals(1, notes.size());
    assertEquals(Actor.SYSTEM_HANDLE, notes.getFirst().authorId());
    assertEquals(ComputerRules.FAILED_NOTE, notes.getFirst().text());
    var own = http.send("GET", "/v1/threads/" + thread + "/computer", http.tokenFor("sam"), null);
    assertEquals(200, own.statusCode());
    assertEquals("The pool tank is full.", YamlUtil.parseMap(own.body()).get("reason"));
    assertEquals(
        403,
        http.send("GET", "/v1/threads/" + thread + "/computer", http.tokenFor("tom"), null)
            .statusCode());

    bench.computers.failure = null;
    assertEquals(202, start(thread, "sam").statusCode());
    bench.executor.quiesce();
    assertEquals(
        ComputerStore.State.RUNNING,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());
  }

  /**
   * A terminal ticket starts a stopped computer as a start does, once the door is offered and the
   * credential may write, and refuses one starting or failed; one with no computer is refused in
   * words, and nothing is made by asking.
   */
  @Test
  void aTicketStartsAStoppedComputerAndMakesNone() throws Exception {
    var thread = plainThread(bench.samId, "th-s4");
    var door = computersWithADoor();
    var sam = new Actor("sam", Role.MEMBER, Actor.Lane.API);
    assertEquals(
        "This thread has no computer yet: Start computer creates one.",
        assertThrows(
                MessagingConflictException.class,
                () -> Actor.call(sam, () -> door.terminal(bench.samId, "tok", thread, null, false)))
            .getMessage());
    assertEquals(List.of(), bench.computers.broughtUp);

    bench.executor.hold();
    start(thread, "sam");
    assertEquals(
        "This thread's computer is starting.",
        assertThrows(
                MessagingConflictException.class,
                () -> Actor.call(sam, () -> door.terminal(bench.samId, "tok", thread, null, false)))
            .getMessage());
    bench.executor.release();
    bench.executor.quiesce();
    var computers = bench.stores.computers();
    computers.moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);

    var noDoorTitles =
        new TerminalSessionTitleStore(
            bench.stores.db(), bench.stores.streamLog(), bench.stores.clock());
    var noDoor =
        new ThreadComputers(
            computers,
            noDoorTitles,
            bench.chat.fdes,
            Optional.empty(),
            new RemoteThreadTerminals(
                bench.stores.runners(), Optional.empty(), noDoorTitles, bench.turns),
            bench.turns);
    assertThrows(
        ApiException.class,
        () -> Actor.call(sam, () -> noDoor.terminal(bench.samId, "tok", thread, null, false)));
    var viewer = new Actor("sam", Role.VIEWER, Actor.Lane.API);
    var readOnly =
        assertThrows(
            ApiException.class,
            () -> Actor.call(viewer, () -> door.terminal(bench.samId, "tok", thread, null, false)));
    assertEquals(ErrorCode.READ_ONLY_CREDENTIAL, readOnly.failure().errorCode());
    assertEquals(1, bench.computers.broughtUp.size(), "no door, no write: nothing started");

    var ticket = Actor.call(sam, () -> door.terminal(bench.samId, "tok", thread, null, false));

    assertEquals("open", ticket.toMap().get("start"));
    bench.executor.quiesce();
    assertEquals(2, bench.computers.broughtUp.size(), "started again");
    assertEquals(
        ComputerStore.State.RUNNING,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());

    var failing = plainThread(bench.samId, "th-s4f");
    bench.computers.failure = new IllegalArgumentException("No pool.");
    start(failing, "sam");
    bench.executor.quiesce();
    assertEquals(
        "This thread's computer could not start: Start computer tries again.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    Actor.call(sam, () -> door.terminal(bench.samId, "tok", failing, null, false)))
            .getMessage());
  }

  /**
   * A ticket that starts a stopped computer is told on the stream as every start is: {@code
   * computer.changed} starting when the ticket is answered, then running once it is up, or failed
   * when it cannot start; so a client holding the ticket waits on news that always comes.
   */
  @Test
  void aTicketThatStartsAStoppedComputerIsToldStartingThenRunningOrFailed() throws Exception {
    var thread = plainThread(bench.samId, "th-s5");
    var door = computersWithADoor();
    var sam = new Actor("sam", Role.MEMBER, Actor.Lane.API);
    start(thread, "sam");
    bench.executor.quiesce();
    var computers = bench.stores.computers();
    computers.moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    var stream = bench.openStream(bench.samId);
    bench.drain(stream);

    bench.executor.hold();
    Actor.call(sam, () -> door.terminal(bench.samId, "tok", thread, null, false));
    assertEquals(1, computerEvents(bench.drain(stream)), "starting, as the ticket is answered");
    bench.executor.release();
    bench.executor.quiesce();
    assertEquals(1, computerEvents(bench.drain(stream)), "running");
    assertEquals(
        ComputerStore.State.RUNNING,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());

    computers.moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    bench.drain(stream);
    bench.computers.failure = new IllegalArgumentException("No pool.");
    Actor.call(sam, () -> door.terminal(bench.samId, "tok", thread, null, false));
    bench.executor.quiesce();
    assertEquals(2, computerEvents(bench.drain(stream)), "starting, then failed");
    assertEquals(
        ComputerStore.State.FAILED,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());
  }

  private static long computerEvents(List<StreamConnection.Delivery> deliveries) {
    return deliveries.stream()
        .filter(delivery -> delivery.event() != null)
        .filter(delivery -> delivery.event().type() == StreamLog.EventType.COMPUTER_CHANGED)
        .count();
  }

  /** The thread's computers with a terminal door that lists no session and tickets every ask. */
  private ThreadComputers computersWithADoor() {
    var door =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                return new PtyMessage.Ticket("t-1");
              }

              @Override
              public PtyMessage sessions(String credential) {
                return new PtyMessage.Sessions(List.of(), null);
              }
            },
            new InetSocketAddress("127.0.0.1", 7900));
    var titles =
        new TerminalSessionTitleStore(
            bench.stores.db(), bench.stores.streamLog(), bench.stores.clock());
    return new ThreadComputers(
        bench.stores.computers(),
        titles,
        bench.chat.fdes,
        Optional.of(door),
        new RemoteThreadTerminals(bench.stores.runners(), Optional.empty(), titles, bench.turns),
        bench.turns);
  }

  /** A thread that shares a workspace that is gone has no computer: a start then makes its own. */
  @Test
  void aSharedWorkspaceFoundGoneLeavesTheThreadNoneAndTheNextStartMakesItsOwn() throws Exception {
    var thread = plainThread(bench.samId, "th-s5");
    bench.share(thread, "gone");
    bench
        .stores
        .computers()
        .moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);

    assertEquals(202, start(thread, "sam").statusCode());
    bench.executor.quiesce();

    assertFalse(bench.stores.threads().thread(bench.samId, thread).value().computer().present());
    assertEquals(202, start(thread, "sam").statusCode());
    bench.executor.quiesce();
    var own = bench.stores.threads().thread(bench.samId, thread).value().computer();
    assertFalse(own.shared());
    assertEquals(ThreadBench.computerOf(thread), own.workspace());
  }

  /**
   * A make left starting by a restart is made again by the next start's recovery; one whose owner
   * may no longer act fails with why; one interrupted is left starting.
   */
  @Test
  void aRestartMakesAgainWhatItLeftStartingAndAGoneOwnerFails() throws Exception {
    var thread = plainThread(bench.samId, "th-s6");
    var gone = plainThread(bench.tomId, "th-s6t");
    var computers = bench.stores.computers();
    computers.begin(bench.samId, thread, List.of(ThreadBench.computerOf(thread)), 4, true);
    computers.begin(bench.tomId, gone, List.of(ThreadBench.computerOf(gone)), 4, true);
    var people = bench.computers.machines().people();
    Function<String, Optional<Actor>> noTom =
        id -> id.equals(bench.tomId) ? Optional.empty() : people.apply(id);
    var woken = new ArrayList<String>();
    var restarted =
        new ComputerStarts(
            computers,
            bench.computers,
            noTom,
            ComputerRules.RUNNING_CAP,
            bench.executor,
            woken::add,
            () -> false);

    restarted.recover();
    bench.executor.quiesce();

    assertEquals(
        ComputerStore.State.RUNNING,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());
    assertEquals(
        "This thread's owner may no longer act on this box.",
        computers.owned(bench.tomId, gone, "No.").value().reason());
    assertEquals(
        List.of(gone, thread).stream().sorted().toList(), woken.stream().sorted().toList());
    assertEquals(List.of(), computers.starting());

    var interrupted = plainThread(bench.samId, "th-s6i");
    bench.computers.failure = new InterruptedException("stop");
    start(interrupted, "sam");
    bench.executor.quiesce();
    assertEquals(List.of(interrupted), bench.stores.computers().starting());
  }

  /**
   * What a turn asks for: nothing for an owner who may not act or no longer sees the thread; else
   * what refuses it, Access's word as the owner first: a workspace no one lets them see is no
   * Environment, a refusal Access's own.
   */
  @Test
  void theTurnsAskIsDecidedAsTheOwner() {
    var thread = plainThread(bench.samId, "th-s7");
    var nobody = starts(id -> Optional.empty());
    assertEquals(Optional.empty(), nobody.forTurn(thread, bench.samId));

    var outsider = starts(id -> Optional.of(new Actor("tom", Role.MEMBER, Actor.Lane.API)));
    assertEquals(Optional.empty(), outsider.forTurn(thread, bench.tomId), "not tom's thread");

    var viewer = starts(id -> Optional.of(new Actor("sam", Role.VIEWER, Actor.Lane.API)));
    var refused = viewer.forTurn(thread, bench.samId).orElseThrow();
    assertEquals(Refusal.Kind.READ_ONLY, ((ComputerRefusal.NotAllowed) refused).refusal().kind());

    var tomsThread = plainThread(bench.tomId, "th-s7t");
    var scoped =
        starts(
            id ->
                Optional.of(
                    new Actor("tom", Role.MEMBER, Actor.Lane.API)
                        .withScope(ProjectScope.of(List.of("beta")))));
    assertEquals(
        Optional.empty(),
        scoped.forTurn(tomsThread, bench.tomId),
        "rule 5: a member's scope does not hide the channel's project");
    var begun =
        bench.stores.computers().owned(bench.tomId, tomsThread, "No.").value().computer().state();
    assertTrue(
        begun == ComputerStore.State.STARTING || begun == ComputerStore.State.RUNNING,
        "tom's computer was begun, and its make may have ended already: " + begun);

    for (var i = 0; i < ComputerRules.RUNNING_CAP; i++) {
      bench
          .stores
          .computers()
          .begin(bench.samId, plainThread(bench.samId, "c-" + i), List.of("t-" + i), 9, true);
    }
    var member = starts(bench.computers.machines().people());
    var over = member.forTurn(thread, bench.samId).orElseThrow();
    assertEquals(4L, ((ComputerRefusal.OverCap) over).refused().running());
    bench.executor.quiesce();
    assertEquals(
        List.of("tom"),
        bench.computers.broughtUp.stream().map(FakeComputers.BroughtUp::as).toList(),
        "only the scoped member's computer was made: nothing of a refused turn");
  }

  /** Words a person reads are said as they are; anything else is the runner's, and logged. */
  @Test
  void aReasonIsAFailuresOwnWordsOnlyWhenWrittenForAPerson() {
    assertEquals("No.", ComputerStarts.reasonOf(new IllegalArgumentException("No.")));
    assertEquals(
        "Refused.", ComputerStarts.reasonOf(new ApiException(ErrorCode.CONFLICT, "Refused.")));
    assertEquals(
        Remedied.state("No pool.", Remedy.NONE).getMessage(),
        ComputerStarts.reasonOf(Remedied.state("No pool.", Remedy.NONE)));
    assertEquals(
        "This runner is creating another workspace, which takes about a minute.",
        ComputerStarts.reasonOf(BusyBoxes.creating()));
    assertEquals(
        PtyAdmission.Unavailable.UNFINISHED,
        ComputerStarts.reasonOf(new IllegalStateException("incus copy: exit 1")));
  }

  /**
   * An agent's turn starts the thread's stopped computer and makes a gone one anew, as its owner,
   * and runs there; a computer gone answers its owner as none.
   */
  @Test
  void aTurnStartsAStoppedComputerAndMakesAGoneOneAnew() throws Exception {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-t", "T", "Go", List.of("claude-code"));
    bench.executor.quiesce();
    bench.chat.says(INIT, ENDS).settle();
    bench.executor.quiesce();
    var computers = bench.stores.computers();
    computers.moved(thread.id(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    bench.post(
        bench.samId,
        thread.id(),
        "m-2",
        "Again",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(2, bench.computers.broughtUp.size(), "started again for the turn");
    bench.chat.says(INIT, ENDS).settle();
    bench.executor.quiesce();

    computers.moved(thread.id(), ComputerStore.State.RUNNING, ComputerStore.State.GONE);
    var gone =
        http.send("GET", "/v1/threads/" + thread.id() + "/computer", http.tokenFor("sam"), null);
    assertRefused(409, "This thread has no computer yet: Start computer creates one.", gone, "");
    bench.computers.running.remove(
        new ComputerMaker.Place("acme", ThreadBench.computerOf(thread.id())));
    bench.post(
        bench.samId,
        thread.id(),
        "m-3",
        "Anew",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(3, bench.computers.broughtUp.size(), "made anew for the turn");
    assertEquals(
        ComputerStore.State.RUNNING,
        bench.stores.threads().thread(bench.samId, thread.id()).value().computer().state());
  }

  /**
   * A turn whose computer's name another thread's holds is told so in the thread, once a message,
   * and nothing is made; a thread that shares a workspace the owner moved to another has its
   * conversation there ended and a new one opened in the workspace it shares now.
   */
  @Test
  void aTurnIsToldANameClashAndFollowsTheWorkspaceItShares() throws Exception {
    var plain = plainThread(bench.samId, "th-n0");
    var second = plainThread(bench.samId, "th-n1");
    var third = plainThread(bench.samId, "th-n2");
    bench.executor.hold();
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-n", "N", "Go", List.of("claude-code"));
    var names = ComputerRules.namesOf("acme", thread.id());
    bench.stores.computers().begin(bench.samId, plain, List.of(names.get(0)), 9, true);
    bench.executor.release();
    bench.executor.quiesce();
    assertEquals(
        names.get(1),
        bench.stores.threads().thread(bench.samId, thread.id()).value().computer().workspace(),
        "a clash takes a longer name");
    bench
        .stores
        .computers()
        .moved(thread.id(), ComputerStore.State.RUNNING, ComputerStore.State.GONE);
    bench.stores.computers().begin(bench.samId, second, List.of(names.get(1)), 9, true);
    bench.stores.computers().begin(bench.samId, third, List.of(names.get(2)), 9, true);
    bench.chat.says(INIT, ENDS).settle();
    bench.executor.quiesce();
    for (var text : List.of("Again", "Once-more")) {
      bench.post(
          bench.samId,
          thread.id(),
          "m-" + text,
          text,
          ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
          List.of());
      bench.executor.quiesce();
    }
    assertEquals(
        List.of(
            "Claude Code cannot work in this thread: another thread's computer is named "
                + names.get(2)
                + "."),
        bench.messages(bench.samId, thread.id()).stream()
            .filter(message -> message.kind() == ThreadMessages.MessageKind.NOTE)
            .map(ThreadMessages.Message::text)
            .toList(),
        "every name held: said once for the cause, however many messages");

    var shared =
        bench.createSharedThread(
            bench.samId, bench.acmeChannel.id(), "th-w", "W", "Go", List.of("claude-code"), "try");
    bench.executor.quiesce();
    bench.chat.says(INIT, ENDS).settle();
    bench.executor.quiesce();
    var old = ThreadChatSessions.openOf(bench, shared.id());
    var other = ChatBench.workspace("other", "sam", bench.samId);
    bench.chat.incus.onOk("incus list ^acme-other$", "[" + other + "]");
    bench.chat.incus.onOk(
        "incus list --format json",
        "[" + other + ", " + ChatBench.workspace("try", "sam", bench.samId) + "]");
    bench.chat.processes.container().holdsInstance("acme-other");
    bench.chat.db.execute(
        "UPDATE thread_computers SET workspace = 'other' WHERE thread_id = ?1", shared.id());

    bench.post(
        bench.samId,
        shared.id(),
        "m-w",
        "There",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    assertTrue(bench.chat.store.find(old.id()).orElseThrow().ended());
    assertEquals("other", ThreadChatSessions.openOf(bench, shared.id()).workspace());
  }

  /**
   * The agent's conversation outlives its computer's stop: a message to a stopped computer starts
   * it, and the turn resumes the same conversation, with all it was told before.
   */
  @Test
  void aStoppedComputerStartsAgainAndTheSameConversationResumes() throws Exception {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-r", "R", "First", List.of("claude-code"));
    bench.executor.quiesce();
    bench.chat.says(INIT, ENDS).settle();
    bench.executor.quiesce();
    var conversation = ThreadChatSessions.openOf(bench, thread.id());
    bench
        .stores
        .computers()
        .moved(thread.id(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    bench.executor.hold();

    bench.post(
        bench.samId,
        thread.id(),
        "m-r",
        "Second",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.release();
    bench.executor.quiesce();

    assertFalse(bench.chat.store.find(conversation.id()).orElseThrow().ended());
    assertEquals(conversation.id(), ThreadChatSessions.openOf(bench, thread.id()).id());
    assertEquals(2, bench.computers.broughtUp.size(), "started again");
    var written = bench.chat.processes.latest().written;
    assertEquals(
        LiveStream.userMessage("@sam (Sam): Second"),
        written.getLast(),
        "the same conversation is handed what is new");
  }

  /**
   * A computer that went between its read and its begin is read again before it is made anew, so a
   * new one is never made unchecked; a turn's ask that meets it waits for the next message.
   */
  @Test
  void aComputerThatWentMeanwhileIsReadAgainBeforeANewOneIsMade() throws Exception {
    var thread = plainThread(bench.samId, "th-c");
    start(thread, "sam");
    bench.executor.quiesce();
    var computers = bench.stores.computers();
    computers.moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    var once = new java.util.concurrent.atomic.AtomicBoolean();
    bench.computers.onHasProject =
        () -> {
          if (once.compareAndSet(false, true)) {
            computers.moved(thread, ComputerStore.State.STOPPED, ComputerStore.State.GONE);
          }
        };

    var started = start(thread, "sam");

    assertEquals(202, started.statusCode(), started.body());
    bench.executor.quiesce();
    assertEquals(2, bench.computers.broughtUp.size());
    assertEquals(
        ComputerStore.State.RUNNING,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());

    computers.moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    once.set(false);
    assertEquals(
        Optional.empty(), starts(bench.computers.machines().people()).forTurn(thread, bench.samId));
    assertFalse(bench.stores.threads().thread(bench.samId, thread).value().computer().present());
  }

  /**
   * A make failing again for the same reason is said once in the thread, a new reason again; a
   * failure, a stop, frees the owner's cap and wakes their threads that wait for a computer.
   */
  @Test
  void aFailureAgainIsSaidOnceAndAFreedCapWakesTheWaiting() throws Exception {
    var thread = plainThread(bench.samId, "th-f");
    bench.computers.failure = new IllegalArgumentException("No pool.");
    for (var i = 0; i < 2; i++) {
      start(thread, "sam");
      bench.executor.quiesce();
    }
    bench.computers.failure = new IllegalArgumentException("No disk.");
    start(thread, "sam");
    bench.executor.quiesce();
    assertEquals(
        2,
        bench.messages(bench.samId, thread).stream()
            .filter(message -> message.kind() == ThreadMessages.MessageKind.NOTE)
            .count());
    bench.computers.failure = null;

    var held = new ArrayList<String>();
    for (var i = 0; i < ComputerRules.RUNNING_CAP; i++) {
      held.add(plainThread(bench.samId, "th-cap-" + i));
      start(held.getLast(), "sam");
    }
    bench.executor.quiesce();
    var waiting =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-wait", "W", "Go", List.of("claude-code"));
    bench.executor.quiesce();
    assertEquals(0, bench.chat.processes.starts.size(), "over the cap: refused, said");
    starts(bench.computers.machines().people()).freed(bench.samId);
    bench.executor.quiesce();
    assertEquals(0, bench.chat.processes.starts.size(), "still over: nothing more is said");
    bench
        .stores
        .computers()
        .moved(held.getFirst(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    starts(bench.computers.machines().people()).freed(bench.samId);
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.starts.size(), "the freed slot woke the waiting thread");
    assertEquals(
        1,
        bench.messages(bench.samId, waiting.id()).stream()
            .filter(message -> message.kind() == ThreadMessages.MessageKind.NOTE)
            .count(),
        "the cap said once");
  }

  /** A server with no turns makes no computer, after the thread's own gates. */
  @Test
  void aServerWithNoTurnsMakesNoComputer() {
    var thread = plainThread(bench.samId, "th-s8");
    var none = MessagingRouter.Turns.none(bench.stores);
    assertThrows(
        MessagingRefusedException.class, () -> none.computers().start(bench.tomId, thread));
    assertThrows(
        MessagingNotFoundException.class,
        () -> none.computers().start(bench.samId, "00000000-0000-7000-8000-00000000dead"));
    var refused =
        assertThrows(ApiException.class, () -> none.computers().start(bench.samId, thread));
    assertEquals("This server makes no computers.", refused.getMessage());
  }

  /** Each refusal's words to the thread name the agent and never what only the owner is told. */
  @Test
  void eachRefusalSaysWhyInTheThread() {
    var agent = "Claude Code";
    assertEquals(
        List.of(
            "Claude Code cannot work in this thread yet: this channel has no Environment. The next"
                + " message here tries again.",
            "Claude Code cannot work in this thread: Sam may not enter a workspace of this"
                + " channel's Environment.",
            "Claude Code cannot work in this thread: this channel's name is too long for a thread's"
                + " computer.",
            "Claude Code cannot work in this thread: this box makes no computer now. No pool. The"
                + " next message here tries again.",
            "Claude Code cannot work in this thread yet: this channel's template has no version,"
                + " and an admin builds it in Environment. The next message here tries again.",
            "Claude Code cannot work in this thread yet: Sam has 1 computer running. It starts once"
                + " one of them stops.",
            "Claude Code cannot work in this thread: another thread's computer is named t-1."),
        refusals().stream().map(refusal -> refusal.inThread(agent, "Sam")).toList());
    assertEquals(
        List.of(409, 403, 409, 500, 409, 409, 409),
        refusals().stream().map(refusal -> status(refusal.toOwner())).toList());
  }

  private List<ComputerRefusal> refusals() {
    var thread = plainThread(bench.samId, "th-r");
    var other = plainThread(bench.samId, "th-r2");
    var computers = bench.stores.computers();
    computers.begin(bench.samId, other, List.of("t-1"), 9, true);
    var taken =
        (ComputerStore.NameTaken)
            assertThrows(
                ComputerStore.NameTaken.class,
                () -> computers.begin(bench.samId, thread, List.of("t-1"), 9, true));
    var over =
        (ComputerStore.OverCap)
            assertThrows(
                ComputerStore.OverCap.class,
                () -> computers.begin(bench.samId, thread, List.of("t-2"), 0, true));
    return List.of(
        new ComputerRefusal.NoEnvironment(),
        new ComputerRefusal.NotAllowed(
            new Refusal(Refusal.Kind.READ_ONLY, "This credential is read-only.", Remedy.NONE)),
        new ComputerRefusal.NameTooLong(),
        new ComputerRefusal.Unavailable("No pool."),
        new ComputerRefusal.NoTemplate(),
        new ComputerRefusal.OverCap(over),
        new ComputerRefusal.NameTaken(taken));
  }

  private static int status(RuntimeException refused) {
    return refused instanceof ApiException api
        ? api.status()
        : refused instanceof ai.singlr.sail.store.MessagingConflictException ? 409 : 0;
  }

  private ComputerStarts starts(Function<String, Optional<Actor>> people) {
    return new ComputerStarts(
        bench.stores.computers(),
        bench.computers,
        people,
        ComputerRules.RUNNING_CAP,
        bench.executor,
        bench.turns::wake,
        () -> false);
  }

  private String plainThread(String owner, String clientId) {
    return bench
        .stores
        .threads()
        .createThread(
            owner,
            bench.acmeChannel.id(),
            clientId,
            "T " + clientId,
            "Hi",
            ThreadStore.Visibility.CHANNEL,
            List.of())
        .value()
        .id();
  }

  private HttpResponse<String> start(String thread, String handle) throws Exception {
    return http.send(
        "POST", "/v1/threads/" + thread + "/computer:start", http.tokenFor(handle), null);
  }

  private static Map<?, ?> computerOf(HttpResponse<String> answer) {
    return (Map<?, ?>) YamlUtil.parseMap(answer.body()).get("computer");
  }

  private static Map<?, ?> errorOf(HttpResponse<String> answer) {
    return (Map<?, ?>) YamlUtil.parseMap(answer.body()).get("error");
  }

  private static void assertRefused(
      int status, String words, HttpResponse<String> answer, String why) {
    assertEquals(status, answer.statusCode(), why + " " + answer.body());
    assertEquals(words, errorOf(answer).get("message"), why);
  }

  private static List<Map<?, ?>> computerEvents(
      List<StreamConnection.Delivery> deliveries, String threadId) {
    return deliveries.stream()
        .filter(delivery -> delivery.event() != null)
        .filter(delivery -> delivery.event().type() == StreamLog.EventType.COMPUTER_CHANGED)
        .filter(delivery -> threadId.equals(delivery.event().threadId()))
        .<Map<?, ?>>map(
            delivery -> (Map<?, ?>) YamlUtil.parseMap(delivery.event().payload()).get("object"))
        .toList();
  }
}
