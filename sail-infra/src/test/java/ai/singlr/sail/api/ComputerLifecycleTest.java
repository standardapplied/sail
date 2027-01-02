/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.Task;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The lifecycle of threads' computers on the bench's clock: what changed outside is told, an idle
 * one is stopped (rule 12), one whose owner left is stopped at once (rule 11), a done or dropped
 * thread's is deleted after 7 days when it holds nothing, else kept (rule 10); a shared one is only
 * told.
 */
class ComputerLifecycleTest {

  @TempDir Path dir;
  private ThreadBench bench;
  private ComputerStarts starts;
  private ComputerLifecycle lifecycle;

  /** The terminal host a lifecycle over a scripted Incus asks who is at its computers. */
  private final FakeHost host = new FakeHost();

  @BeforeEach
  void setUp() {
    bench = new ThreadBench(dir);
    starts =
        new ComputerStarts(
            bench.stores.computers(),
            bench.computers,
            bench.computers.machines().people(),
            ComputerRules.RUNNING_CAP,
            bench.executor,
            woken -> {},
            () -> false);
    lifecycle =
        new ComputerLifecycle(bench.stores.computers(), bench.computers, starts, bench.chat.clock);
  }

  @AfterEach
  void tearDown() {
    bench.close();
  }

  /**
   * A stop, a start and a delete made outside the server are each told once by {@code
   * computer.changed}, a shared computer's too; one deleted is none.
   */
  @Test
  void whatChangedOutsideIsTold() {
    var stopped = running("th-1");
    var started = running("th-2");
    var deleted = running("th-3");
    var shared = thread("th-4");
    bench.share(shared, "try");
    bench
        .stores
        .computers()
        .moved(started, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    bench.computers.running.put(place(stopped), false);
    bench.computers.running.put(place(started), true);
    bench.computers.running.remove(place(deleted));
    bench.computers.running.put(new ComputerMaker.Place("acme", "try"), false);
    var sam = bench.openStream(bench.samId);
    bench.drain(sam);

    lifecycle.sweep();
    lifecycle.sweep();

    assertEquals(ComputerStore.State.STOPPED, state(stopped));
    assertEquals(ComputerStore.State.RUNNING, state(started));
    assertEquals(ComputerStore.State.GONE, state(deleted));
    assertEquals(ComputerStore.State.STOPPED, state(shared));
    assertEquals(4, computerEvents(bench.drain(sam)), "each told once");
    assertEquals(List.of(), bench.computers.stopped, "nothing stopped by the pass itself");
  }

  /**
   * A computer of its own with no turn open and nothing in it is stopped once it has been idle 2 h
   * since the latest of its start, its last turn and this pass last finding something in it.
   */
  @Test
  void anIdleComputerIsStoppedAfterTwoHours() {
    var idle = running("th-1");
    var held = running("th-2");
    var shared = thread("th-3");
    bench.share(shared, "try");
    bench.computers.attended.add(place(held));

    bench.chat.clock.advance(ComputerRules.IDLE.minusMinutes(1));
    lifecycle.sweep();
    assertEquals(List.of(), bench.computers.stopped);
    bench.computers.attended.clear();

    bench.chat.clock.advance(Duration.ofMinutes(1));
    lifecycle.sweep();
    assertEquals(List.of(place(idle)), bench.computers.stopped);
    assertEquals(ComputerStore.State.STOPPED, state(idle));
    assertEquals(ComputerStore.State.RUNNING, state(held), "it was in use a minute ago");

    bench.chat.clock.advance(ComputerRules.IDLE);
    lifecycle.sweep();
    assertEquals(List.of(place(idle), place(held)), bench.computers.stopped);
    assertEquals(ComputerStore.State.RUNNING, state(shared), "a shared one is never stopped");
  }

  /**
   * A computer started, or made, while a pass reads the box is left to the next pass: its word is
   * newer than what the pass read, so it is neither retired nor said stopped or gone.
   */
  @Test
  void aComputerStartedWhileThePassReadsIsLeftToTheNext() {
    var thread = running("th-1");
    var tasks = new TaskStore(bench.chat.db, bench.stores.streamLog(), bench.chat.clock);
    tasks.put(bench.samId, thread, change(null));
    tasks.put(bench.samId, thread, change(Task.Stage.DONE));
    bench
        .stores
        .computers()
        .moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    bench.computers.running.put(place(thread), false);
    bench.chat.clock.advance(ComputerRules.DONE_KEPT);
    bench.computers.onSeen =
        () -> {
          var begun =
              bench.stores.computers().begin(bench.samId, thread, List.of("ignored"), 9, true);
          bench.stores.computers().ran(thread, begun.value().attempt(), null);
        };

    lifecycle.sweep();

    assertEquals(List.of(), bench.computers.retired);
    assertEquals(ComputerStore.State.RUNNING, state(thread));
  }

  /**
   * A workspace Incus lists once without its keys is gone only when the next pass misses it too.
   */
  @Test
  void aComputerMissedOnceIsGoneOnlyWhenMissedTwice() {
    var thread = running("th-1");
    bench.computers.running.remove(place(thread));
    lifecycle.sweep();
    assertEquals(ComputerStore.State.RUNNING, state(thread));
    bench.computers.running.put(place(thread), true);
    lifecycle.sweep();
    bench.computers.running.remove(place(thread));
    lifecycle.sweep();
    assertEquals(ComputerStore.State.RUNNING, state(thread), "seen in between, so missed once");
    lifecycle.sweep();
    assertEquals(ComputerStore.State.GONE, state(thread));
  }

  /**
   * A done thread's running computer that holds work is kept and said stopped; one whose row went
   * between the listing and its turn is left; an owner gone with a stopped computer stops nothing.
   */
  @Test
  void aKeptComputerIsSaidStoppedAndWhatWentMeanwhileIsLeft() {
    var holding = running("th-1");
    var went = running("th-2");
    var stopped = running("th-3");
    var tasks = new TaskStore(bench.chat.db, bench.stores.streamLog(), bench.chat.clock);
    tasks.put(bench.samId, holding, change(null));
    tasks.put(bench.samId, holding, change(Task.Stage.DONE));
    bench.computers.holdsWork.put(place(holding), ComputerMaker.Why.UNSAVED);
    bench.chat.clock.advance(ComputerRules.DONE_KEPT);
    bench
        .stores
        .computers()
        .moved(stopped, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    bench.computers.running.put(place(stopped), false);
    bench.computers.onSeen =
        () ->
            bench
                .stores
                .computers()
                .moved(went, ComputerStore.State.RUNNING, ComputerStore.State.GONE);

    lifecycle.sweep();

    assertEquals(ComputerStore.State.STOPPED, state(holding), "kept, and said stopped");
    assertEquals(ComputerStore.State.GONE, state(went));
    assertFalse(bench.computers.stopped.contains(place(went)));
    bench.computers.stopped.clear();
    bench.stores.channels().removeMember(bench.samId, bench.acmeChannel.id(), bench.samId);
    lifecycle.ownersGone();
    assertEquals(List.of(), bench.computers.stopped, "nothing runs to stop");
  }

  /** The pass {@link ThreadTurns#start} registers is the lifecycle's. */
  @Test
  void theTurnsStartTheLifecyclesPass() {
    var thread = running("th-1");
    bench.turns.start(Duration.ofMinutes(5));
    bench.computers.running.remove(place(thread));
    bench.computersPass().run();
    bench.computersPass().run();
    assertEquals(ComputerStore.State.GONE, state(thread));
  }

  /**
   * A workspace of the computer's name labelled for another thread is no computer of this one's:
   * gone once two passes find it so, never stopped as this thread's.
   */
  @Test
  void aWorkspaceLabelledForAnotherThreadIsNotThisOnesComputer() {
    var thread = running("th-1");
    bench.computers.threads.put(place(thread), "another-thread");
    bench.chat.clock.advance(ComputerRules.IDLE);
    lifecycle.sweep();
    assertEquals(ComputerStore.State.RUNNING, state(thread));
    lifecycle.sweep();
    assertEquals(ComputerStore.State.GONE, state(thread));
    assertEquals(List.of(), bench.computers.stopped);
  }

  /** A thread a make holds is left to the next pass; the pass goes on to the others. */
  @Test
  void aThreadAMakeHoldsIsLeftToTheNextPass() throws Exception {
    var held = running("th-1");
    var idle = running("th-2");
    bench.chat.clock.advance(ComputerRules.IDLE);
    var holding = new java.util.concurrent.CountDownLatch(1);
    var release = new java.util.concurrent.CountDownLatch(1);
    var maker =
        Thread.ofVirtual()
            .start(
                () ->
                    starts.exclusive(
                        held,
                        () -> {
                          holding.countDown();
                          try {
                            release.await();
                          } catch (InterruptedException interrupted) {
                            Thread.currentThread().interrupt();
                          }
                        }));
    holding.await();

    lifecycle.sweep();
    lifecycle.ownersGone();

    release.countDown();
    maker.join();
    assertEquals(ComputerStore.State.RUNNING, state(held), "left to the next pass");
    assertEquals(ComputerStore.State.STOPPED, state(idle));
  }

  /**
   * A kept computer is looked at again a day on: retired then once its work is pushed, not before.
   */
  @Test
  void aKeptComputerIsLookedAtAgainADayOn() {
    var thread = running("th-1");
    var tasks = new TaskStore(bench.chat.db, bench.stores.streamLog(), bench.chat.clock);
    tasks.put(bench.samId, thread, change(null));
    tasks.put(bench.samId, thread, change(Task.Stage.DONE));
    bench.computers.holdsWork.put(place(thread), ComputerMaker.Why.UNSAVED);
    bench.chat.clock.advance(ComputerRules.DONE_KEPT);
    lifecycle.sweep();
    assertEquals(List.of(place(thread)), bench.computers.retired);
    assertEquals(
        List.of(ComputerRules.keptNote(ComputerMaker.Why.UNSAVED)),
        notes(thread),
        "told once it is kept");

    bench.computers.holdsWork.clear();
    bench.chat.clock.advance(Duration.ofHours(1));
    lifecycle.sweep();
    assertEquals(List.of(place(thread)), bench.computers.retired, "not again within the day");
    bench.computers.holdsWork.put(place(thread), ComputerMaker.Why.UNSAVED);
    bench.chat.clock.advance(ComputerRules.KEPT_RECHECK);
    lifecycle.sweep();
    assertEquals(
        List.of(ComputerRules.keptNote(ComputerMaker.Why.UNSAVED)),
        notes(thread),
        "not told again as it is kept");
    bench.computers.holdsWork.clear();
    bench.chat.clock.advance(ComputerRules.KEPT_RECHECK);
    lifecycle.sweep();
    assertEquals(List.of(place(thread), place(thread), place(thread)), bench.computers.retired);
    assertEquals(ComputerStore.State.GONE, state(thread));
  }

  /**
   * A keep is told once, in the words for why, recorded with the note (newest first here): a
   * lifecycle that starts afresh (a restart) does not tell it again; the computer started, or its
   * thread reopened and done again, lets the next keep be told, each in its own words.
   */
  @Test
  void aKeepIsToldOnceInItsOwnWordsAndAgainOnlyAfterAStartOrAReopen() {
    var thread = running("th-1");
    var tasks = new TaskStore(bench.chat.db, bench.stores.streamLog(), bench.chat.clock);
    tasks.put(bench.samId, thread, change(null));
    tasks.put(bench.samId, thread, change(Task.Stage.DONE));
    bench.computers.holdsWork.put(place(thread), ComputerMaker.Why.UNREAD);
    bench.chat.clock.advance(ComputerRules.DONE_KEPT);
    lifecycle.sweep();
    var unread = ComputerRules.keptNote(ComputerMaker.Why.UNREAD);
    assertEquals(List.of(unread), notes(thread));

    var restarted =
        new ComputerLifecycle(bench.stores.computers(), bench.computers, starts, bench.chat.clock);
    restarted.sweep();
    assertEquals(2, bench.computers.retired.size(), "looked at again, its memory gone");
    assertEquals(List.of(unread), notes(thread), "not told again after a restart");

    bench.computers.running.put(place(thread), true);
    restarted.sweep();
    assertEquals(ComputerStore.State.RUNNING, state(thread), "started outside the server");
    bench.computers.holdsWork.put(place(thread), ComputerMaker.Why.MISSING);
    bench.chat.clock.advance(ComputerRules.KEPT_RECHECK);
    restarted.sweep();
    var missing = ComputerRules.keptNote(ComputerMaker.Why.MISSING);
    assertEquals(List.of(missing, unread), notes(thread), "told again once it was started");

    tasks.put(bench.samId, thread, change(Task.Stage.READY));
    tasks.put(bench.samId, thread, change(Task.Stage.DONE));
    bench.computers.holdsWork.put(place(thread), ComputerMaker.Why.UNSAVED);
    bench.chat.clock.advance(ComputerRules.DONE_KEPT);
    restarted.sweep();
    assertEquals(
        List.of(ComputerRules.keptNote(ComputerMaker.Why.UNSAVED), missing, unread),
        notes(thread),
        "told again once it was done again");
  }

  /**
   * A kept computer started again within its day is still stopped when idle: the keep holds its
   * look back, not the idle rule.
   */
  @Test
  void aKeptComputerStartedAgainIsStillStoppedWhenIdle() {
    var thread = running("th-1");
    var tasks = new TaskStore(bench.chat.db, bench.stores.streamLog(), bench.chat.clock);
    tasks.put(bench.samId, thread, change(null));
    tasks.put(bench.samId, thread, change(Task.Stage.DONE));
    bench.computers.holdsWork.put(place(thread), ComputerMaker.Why.UNREAD);
    bench.chat.clock.advance(ComputerRules.DONE_KEPT);
    lifecycle.sweep();
    bench.computers.running.put(place(thread), true);
    lifecycle.sweep();
    assertEquals(ComputerStore.State.RUNNING, state(thread));

    bench.chat.clock.advance(ComputerRules.IDLE);
    lifecycle.sweep();

    assertEquals(List.of(place(thread)), bench.computers.retired, "not looked at again yet");
    assertEquals(List.of(place(thread)), bench.computers.stopped, "stopped, idle");
    assertEquals(ComputerStore.State.STOPPED, state(thread));
  }

  /** A turn open keeps its computer running, however long. */
  @Test
  void anOpenTurnKeepsItRunning() {
    var thread = running("th-1");
    bench.chat.db.execute(
        "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to, since)"
            + " VALUES (?1, 1, 'claude-code', 's1', 0, 1, 0)",
        thread);

    bench.chat.clock.advance(ComputerRules.IDLE.multipliedBy(3));
    lifecycle.sweep();

    assertEquals(List.of(), bench.computers.stopped);
    assertEquals(ComputerStore.State.RUNNING, state(thread));
  }

  /**
   * An owner who left the channel has their computers stopped at once, nothing deleted, a shared
   * one left as it is; and by the pass when nothing told it.
   */
  @Test
  void anOwnerWhoLeftHasTheirComputersStoppedAtOnce() {
    var thread = running("th-1");
    var other = running("th-2");
    var shared = thread("th-3");
    bench.share(shared, "try");
    bench.stores.channels().removeMember(bench.samId, bench.acmeChannel.id(), bench.samId);

    lifecycle.ownersGone();

    assertEquals(List.of(place(thread), place(other)), bench.computers.stopped);
    assertEquals(ComputerStore.State.STOPPED, state(thread));
    assertEquals(List.of(), bench.computers.retired);

    bench.computers.stopped.clear();
    var third = runningIn(bench.betaChannel.id(), "th-4");
    bench.stores.channels().removeMember(bench.samId, bench.betaChannel.id(), bench.samId);
    bench.computers.running.put(new ComputerMaker.Place("acme", "try"), true);
    lifecycle.sweep();
    assertEquals(
        List.of(new ComputerMaker.Place("beta", ThreadBench.computerOf(third))),
        bench.computers.stopped);
  }

  /**
   * Seven days after its task is done or dropped, a computer whose repositories hold nothing is
   * deleted, none; one that holds work is kept, stopped, and not asked again.
   */
  @Test
  void aDoneThreadsComputerIsDeletedAfterSevenDaysOrKept() {
    var done = running("th-1");
    var dropped = running("th-2");
    var holding = running("th-3");
    var tasks = new TaskStore(bench.chat.db, bench.stores.streamLog(), bench.chat.clock);
    for (var thread : List.of(done, holding)) {
      tasks.put(bench.samId, thread, change(null));
      tasks.put(bench.samId, thread, change(Task.Stage.DONE));
    }
    tasks.put(bench.samId, dropped, change(null));
    tasks.put(bench.samId, dropped, change(Task.Stage.DROPPED));
    bench
        .stores
        .computers()
        .moved(dropped, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    bench.computers.running.put(place(dropped), false);
    bench.computers.holdsWork.put(place(holding), ComputerMaker.Why.UNSAVED);

    bench.chat.clock.advance(ComputerRules.DONE_KEPT.minusMinutes(1));
    bench.computers.attended.add(place(done));
    lifecycle.sweep();
    assertEquals(List.of(), bench.computers.retired);
    bench.computers.attended.clear();

    bench.chat.clock.advance(Duration.ofMinutes(1));
    lifecycle.sweep();
    lifecycle.sweep();

    assertEquals(List.of(place(done), place(dropped), place(holding)), bench.computers.retired);
    assertEquals(ComputerStore.State.GONE, state(done));
    assertEquals(ComputerStore.State.GONE, state(dropped));
    assertEquals(ComputerStore.State.STOPPED, state(holding), "kept, stopped");
  }

  /**
   * Rule 12 on the measure itself ({@link Presence}): a computer whose one exec is a terminal
   * session whose window was closed, a shell that runs on, is nobody's, and rests 2 h after its
   * start, as any idle one does.
   */
  @Test
  void aComputerWithOnlyAClosedTerminalsShellRestsAfterTwoHours() throws Exception {
    var thread = running("th-1");
    host.at(place(thread), 1, 0);
    var resting = restingOver(thread, 1);

    bench.chat.clock.advance(ComputerRules.IDLE.minusMinutes(1));
    resting.lifecycle().sweep();
    assertFalse(resting.stopped(), "not idle 2 h yet");

    bench.chat.clock.advance(Duration.ofMinutes(1));
    resting.lifecycle().sweep();
    assertTrue(resting.stopped());
    assertEquals(ComputerStore.State.STOPPED, state(thread));
  }

  /**
   * Someone at a computer, as the terminal host and Incus count them together, keeps it running
   * however long: a client attached to its session, a files connection's watch beside a shell whose
   * window was closed (two execs, one session), a shell the command line holds open (an exec that
   * is no session), and its thread's turn open beside a closed terminal's shell.
   */
  @Test
  void someoneAtAComputerKeepsItRunning() throws Exception {
    record Case(String client, String why, int live, int attached, int operations) {}
    var cases =
        List.of(
            new Case("attached", "a client attached to its session", 1, 1, 1),
            new Case("files", "a files connection beside a closed terminal's shell", 1, 0, 2),
            new Case("cli", "a shell the command line holds open", 0, 0, 1));
    for (var each : cases) {
      var thread = running(each.client());
      host.at(place(thread), each.live(), each.attached());
      var resting = restingOver(thread, each.operations());
      bench.chat.clock.advance(ComputerRules.IDLE.multipliedBy(3));
      resting.lifecycle().sweep();
      assertFalse(resting.stopped(), each.why());
      assertEquals(ComputerStore.State.RUNNING, state(thread), each.why());
    }

    var turning = running("turning");
    bench.chat.db.execute(
        "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to, since)"
            + " VALUES (?1, 1, 'claude-code', 's1', 0, 1, 0)",
        turning);
    host.at(place(turning), 1, 0);
    var resting = restingOver(turning, 1);
    bench.chat.clock.advance(ComputerRules.IDLE.multipliedBy(3));
    resting.lifecycle().sweep();
    assertFalse(resting.stopped(), "its turn is open");
  }

  /**
   * Who is at a computer that cannot be read keeps it running: when the pass reads the box, though
   * the rest would find nobody, and when the rest asks again under the workspace's lock.
   */
  @Test
  void aComputerNobodyCanSayWhoIsAtIsNotStopped() throws Exception {
    var thread = running("th-1");
    host.at(place(thread), 1, 0);
    host.unread = new IOException("the host does not answer");
    host.onAsked = () -> host.unread = null;
    var resting = restingOver(thread, 1);
    bench.chat.clock.advance(ComputerRules.IDLE);
    resting.lifecycle().sweep();
    assertFalse(resting.stopped(), "unread as the pass reads the box");

    host.onAsked = () -> host.unread = new IOException("the host went away");
    resting.lifecycle().sweep();
    assertFalse(resting.stopped(), "unread as the rest asks again");
    assertEquals(ComputerStore.State.RUNNING, state(thread));
  }

  /**
   * A pass that cannot read who is at a computer neither stops it nor starts its idle time again:
   * once the next pass can, a computer idle 2 h is stopped then.
   */
  @Test
  void aPassThatCannotReadWhoIsAtAComputerStartsNoIdleTimeAgain() {
    var thread = running("th-1");
    bench.computers.unattended = "the host does not answer";
    bench.chat.clock.advance(ComputerRules.IDLE);
    lifecycle.sweep();
    assertEquals(List.of(), bench.computers.stopped);

    bench.computers.unattended = null;
    lifecycle.sweep();
    assertEquals(List.of(place(thread)), bench.computers.stopped);
  }

  /**
   * A person who attaches between the pass's read and the stop is seen by the rest, which asks
   * again under the workspace's lock: the computer is left running, and its 2 h count from then.
   */
  @Test
  void aPersonWhoAttachesBetweenThePassAndTheStopKeepsItRunning() throws Exception {
    var thread = running("th-1");
    host.at(place(thread), 1, 0);
    host.onAsked = () -> host.at(place(thread), 1, 1);
    var resting = restingOver(thread, 1);
    bench.chat.clock.advance(ComputerRules.IDLE);
    resting.lifecycle().sweep();
    assertFalse(resting.stopped(), "attached by the time the rest asked");

    host.onAsked = () -> {};
    host.at(place(thread), 1, 0);
    bench.chat.clock.advance(ComputerRules.IDLE.minusMinutes(1));
    resting.lifecycle().sweep();
    assertFalse(resting.stopped(), "2 h from when they were found at it");
    bench.chat.clock.advance(Duration.ofMinutes(1));
    resting.lifecycle().sweep();
    assertTrue(resting.stopped());
  }

  /** A box that cannot be read, or a stop that fails, decides nothing. */
  @Test
  void aFailureDecidesNothing() {
    var thread = running("th-1");
    bench.computers.unseen = new IOException("incus is down");
    bench.chat.clock.advance(ComputerRules.IDLE.multipliedBy(2));
    lifecycle.sweep();
    lifecycle.sweep();
    assertEquals(ComputerStore.State.RUNNING, state(thread));

    bench.computers.unseen = new InterruptedException("stop");
    lifecycle.sweep();
    assertTrue(Thread.interrupted(), "the interrupt is kept");

    bench.computers.unseen = null;
    bench.computers.failure = new IOException("incus stop failed");
    lifecycle.sweep();
    bench.stores.channels().removeMember(bench.samId, bench.acmeChannel.id(), bench.samId);
    lifecycle.ownersGone();
    assertEquals(ComputerStore.State.RUNNING, state(thread));

    bench.computers.failure = new InterruptedException("stop");
    lifecycle.ownersGone();
    assertTrue(Thread.interrupted(), "the interrupt is kept");
    lifecycle.sweep();
    assertTrue(Thread.interrupted(), "the interrupt is kept");
    assertFalse(bench.computers.running.isEmpty());
  }

  /**
   * A database that cannot be read stops no pass and no owner's stop: each says why and returns.
   */
  @Test
  void aStoreThatCannotBeReadDecidesNothing() {
    var closed = Sqlite.openMemory();
    var broken =
        new ComputerLifecycle(
            new ComputerStore(closed, bench.stores.streamLog(), bench.chat.clock),
            bench.computers,
            starts,
            bench.chat.clock);
    closed.close();

    broken.ownersGone();
    broken.sweep();

    assertEquals(List.of(), bench.computers.stopped);
  }

  /** A lifecycle over a scripted Incus, and that Incus. */
  private record Resting(ComputerLifecycle lifecycle, ScriptedShellExecutor box, String instance) {
    boolean stopped() {
      return box.invocations().contains("incus stop " + instance);
    }
  }

  /**
   * A lifecycle that decides on the real measure: thread {@code thread}'s running computer on a
   * scripted Incus that runs {@code operations} execs in it and stops it when asked, {@link #host}
   * the terminal host.
   */
  private Resting restingOver(String thread, int operations) {
    var name = ThreadBench.computerOf(thread);
    var instance = "acme-" + name;
    var running =
        WorkspaceDoorsTest.workspace("Running", ", \"user.sail.thread\": \"" + thread + "\"")
            .replace("acme-try", instance)
            .replace(
                "\"user.sail.workspace\": \"try\"", "\"user.sail.workspace\": \"" + name + "\"");
    var execs =
        Stream.generate(
                () ->
                    "{\"status\": \"Running\", \"resources\": {\"instances\":"
                        + " [\"/1.0/instances/"
                        + instance
                        + "?project=default\"]}}")
            .limit(operations)
            .collect(Collectors.joining(", ", "[", "]"));
    var box =
        new ScriptedShellExecutor()
            .onOk("incus storage list --format json", TestWorkspaces.POOL)
            .onOk("incus list --format json", "[" + running + "]")
            .onOk("incus operation list --format json", execs)
            .onOk("incus stop " + instance);
    var computers = IncusComputersTest.over(box, dir, host, (project, workspace) -> {});
    var over =
        new ComputerStarts(
            bench.stores.computers(),
            computers,
            bench.computers.machines().people(),
            ComputerRules.RUNNING_CAP,
            bench.executor,
            woken -> {},
            () -> false);
    return new Resting(
        new ComputerLifecycle(bench.stores.computers(), computers, over, bench.chat.clock),
        box,
        instance);
  }

  private List<String> notes(String thread) {
    return bench.messages(bench.samId, thread).stream()
        .filter(message -> message.kind() == ThreadMessages.MessageKind.NOTE)
        .map(ThreadMessages.Message::text)
        .toList();
  }

  private String running(String clientId) {
    return runningIn(bench.acmeChannel.id(), clientId);
  }

  private String runningIn(String channelId, String clientId) {
    var thread = threadIn(channelId, clientId);
    var begun =
        bench
            .stores
            .computers()
            .begin(bench.samId, thread, List.of(ThreadBench.computerOf(thread)), 9, true);
    bench.stores.computers().ran(thread, begun.value().attempt(), "v1");
    var project = channelId.equals(bench.acmeChannel.id()) ? "acme" : "beta";
    var place = new ComputerMaker.Place(project, ThreadBench.computerOf(thread));
    bench.computers.running.put(place, true);
    bench.computers.threads.put(place, thread);
    return thread;
  }

  private String thread(String clientId) {
    return threadIn(bench.acmeChannel.id(), clientId);
  }

  private String threadIn(String channelId, String clientId) {
    return bench
        .stores
        .threads()
        .createThread(
            bench.samId,
            channelId,
            clientId,
            "T " + clientId,
            "Hi",
            ThreadStore.Visibility.CHANNEL,
            List.of())
        .value()
        .id();
  }

  private static ComputerMaker.Place place(String thread) {
    return new ComputerMaker.Place("acme", ThreadBench.computerOf(thread));
  }

  private ComputerStore.State state(String thread) {
    return bench
        .chat
        .db
        .queryOne(
            "SELECT state FROM thread_computers WHERE thread_id = ?1",
            row -> ComputerStore.State.of(row.text(0)).orElseThrow(),
            thread)
        .orElseThrow();
  }

  private static TaskStore.Change change(Task.Stage stage) {
    return new TaskStore.Change(stage, null, null, null, null, null);
  }

  private static long computerEvents(List<StreamConnection.Delivery> deliveries) {
    return deliveries.stream()
        .filter(delivery -> delivery.event() != null)
        .filter(delivery -> delivery.event().type() == StreamLog.EventType.COMPUTER_CHANGED)
        .count();
  }

  @Test
  void sweepSkipsUnreachableRunnersAndSeenScopesByRunner() {
    var cloud =
        bench
            .stores
            .runners()
            .enroll("cloud-s", RunnerStore.Kind.CLOUD_INCUS, null, 8, bench.adaId)
            .value();
    var runnerId = cloud.runner().id();
    var threadId = threadIn(bench.acmeChannel.id(), "c-unreach");
    bench
        .stores
        .db()
        .execute(
            "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since,"
                + " attempt, runner_id) VALUES (?1, 'acme', 'ws-unreach', 'running', 0, ?2, 1, ?3)",
            threadId,
            bench.stores.clock().instant(),
            runnerId);
    var samActor = new Actor("sam", Role.MEMBER, Actor.Lane.API);
    var remoteLifecycle =
        new ComputerLifecycle(
            bench.stores.computers(),
            new ComputerMaker() {
              @Override
              public boolean hasProject(String project) {
                return true;
              }

              @Override
              public Readiness readiness(String project) {
                return new Ready("v1");
              }

              @Override
              public String bringUp(Place place, String tid, String title, boolean shared) {
                return "v1";
              }

              @Override
              public Seen seen() {
                return new Seen(
                    Map.of(),
                    Set.of(),
                    Set.of(),
                    Map.of(),
                    Optional.empty(),
                    Set.of(runnerId),
                    Map.of());
              }

              @Override
              public Ends ends() {
                throw new UnsupportedOperationException();
              }

              @Override
              public boolean rest(Place place, String tid) {
                return true;
              }

              @Override
              public Optional<Kept> retire(Place place, String tid) {
                return Optional.empty();
              }
            },
            new ComputerStarts(
                bench.stores.computers(),
                bench.computers,
                id -> Optional.of(samActor),
                4,
                Runnable::run,
                ignored -> {},
                () -> false),
            bench.stores.clock());
    remoteLifecycle.sweep();
    assertEquals(
        ComputerStore.State.RUNNING,
        bench.stores.threads().thread(bench.samId, threadId).value().computer().state());

    var emptySeen =
        new ComputerMaker.Seen(Map.of(), Set.of(), Set.of(), Map.of(), Optional.empty());
    assertEquals(emptySeen, emptySeen.forRunner(null));
    assertEquals(ComputerMaker.Seen.EMPTY, emptySeen.forRunner("missing-runner"));
    var remoteSeen =
        new ComputerMaker.Seen(
            Map.of(new ComputerMaker.Place("p", "w"), true),
            Set.of(),
            Set.of(),
            Map.of(new ComputerMaker.Place("p", "w"), "tid-1"),
            Optional.empty());
    var combinedSeen =
        new ComputerMaker.Seen(
            Map.of(),
            Set.of(),
            Set.of(),
            Map.of(),
            Optional.empty(),
            Set.of(),
            Map.of("r1", remoteSeen));
    assertEquals(remoteSeen, combinedSeen.forRunner("r1"));
    assertEquals(ComputerMaker.Seen.EMPTY, combinedSeen.forRunner("r2"));
    var nullRemoteSeen =
        new ComputerMaker.Seen(
            Map.of(), Set.of(), Set.of(), Map.of(), Optional.empty(), null, null);
    assertEquals(Set.of(), nullRemoteSeen.unreachableRunners());
    assertEquals(Map.of(), nullRemoteSeen.remote());
  }

  @Test
  void stoppedSandboxesRetireByOwnerDoneInactivityAndNewThreadRoutineTtlWhileDeskAndKeptSurvive() {
    var routines = new RoutineStore(bench.chat.db, bench.chat.clock);
    var deskRoutine =
        routines
            .create(
                bench.samId,
                new RoutineTypes.CreateSpec(
                    "daily-ops",
                    "Daily Ops",
                    "",
                    true,
                    RoutineTypes.TriggerKind.SCHEDULE,
                    "0 8 * * 1-5",
                    "UTC",
                    bench.acmeChannel.id(),
                    bench.samId,
                    "claude-code",
                    "Brief.",
                    RoutineTypes.ThreadMode.REUSE_THREAD,
                    500L,
                    RoutineTypes.ApprovalPolicy.ASK_OUTBOUND),
                true)
            .value()
            .routine();
    var deskThread = deskRoutine.threadId();
    var deskBegun =
        bench
            .stores
            .computers()
            .begin(bench.samId, deskThread, List.of(ThreadBench.computerOf(deskThread)), 9, true);
    bench.stores.computers().ran(deskThread, deskBegun.value().attempt(), "v1");
    bench.computers.running.put(place(deskThread), true);
    bench.computers.threads.put(place(deskThread), deskThread);
    var tasks = new TaskStore(bench.chat.db, bench.stores.streamLog(), bench.chat.clock);
    tasks.put(bench.samId, deskThread, change(null));
    tasks.put(bench.samId, deskThread, change(Task.Stage.DONE));

    var oneOffRoutine =
        routines
            .create(
                bench.samId,
                new RoutineTypes.CreateSpec(
                    "hook-triage",
                    "Hook Triage",
                    "",
                    true,
                    RoutineTypes.TriggerKind.WEBHOOK,
                    null,
                    "UTC",
                    bench.acmeChannel.id(),
                    bench.samId,
                    "claude-code",
                    "Triage.",
                    RoutineTypes.ThreadMode.NEW_THREAD,
                    500L,
                    RoutineTypes.ApprovalPolicy.ASK_OUTBOUND),
                true)
            .value()
            .routine();
    var routineRunThread = running("th-routine-run");
    var claimed =
        routines
            .claimManual(bench.samId, oneOffRoutine.id(), true, bench.chat.clock.instant())
            .orElseThrow();
    routines.attachThread(claimed.run().id(), oneOffRoutine.id(), routineRunThread, false);
    routines.completeRun(
        claimed.run().id(),
        RoutineTypes.RunStatus.COMPLETED,
        0L,
        "Done",
        null,
        bench.chat.clock.instant());

    var waitingApprovalThread = running("th-routine-approval");
    var waitingClaim =
        routines
            .claimManual(bench.samId, oneOffRoutine.id(), true, bench.chat.clock.instant())
            .orElseThrow();
    routines.attachThread(
        waitingClaim.run().id(), oneOffRoutine.id(), waitingApprovalThread, false);
    bench.chat.db.execute(
        "UPDATE routine_runs SET status = 'waiting_approval' WHERE id = ?1",
        waitingClaim.run().id());

    var regularStopped = running("th-regular-stopped");
    var holdingStopped = running("th-holding-stopped");
    bench.computers.holdsWork.put(place(holdingStopped), ComputerMaker.Why.UNSAVED);
    for (var tid :
        List.of(routineRunThread, waitingApprovalThread, regularStopped, holdingStopped)) {
      bench.stores.computers().moved(tid, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
      bench.computers.running.put(place(tid), false);
    }

    var ownerDoneThread = running("th-owner-done");
    var ownerDoneActiveThread = running("th-owner-done-active");
    var reopenedThread = running("th-reopened");
    for (var tid : List.of(ownerDoneThread, ownerDoneActiveThread, reopenedThread)) {
      bench.chat.db.execute(
          "INSERT INTO thread_reads (thread_id, person_id, seq, done_at)"
              + " VALUES (?1, ?2, 1, ?3)"
              + " ON CONFLICT (thread_id, person_id) DO UPDATE SET done_at = excluded.done_at",
          tid,
          bench.samId,
          bench.chat.clock.instant());
    }
    bench.stores.threads().reopenThread(bench.samId, reopenedThread);

    var keptSandbox = running("th-keep-alive");
    bench.stores.computers().setKeepAlive(bench.samId, keptSandbox, true);
    bench.chat.db.execute(
        "INSERT INTO thread_reads (thread_id, person_id, seq, done_at)"
            + " VALUES (?1, ?2, 1, ?3)"
            + " ON CONFLICT (thread_id, person_id) DO UPDATE SET done_at = excluded.done_at",
        keptSandbox,
        bench.samId,
        bench.chat.clock.instant());

    var externalStop = running("th-external-stop");
    bench.computers.attended.add(place(externalStop));

    bench.chat.clock.advance(ComputerRules.IDLE);
    lifecycle.sweep();
    assertEquals(ComputerStore.State.STOPPED, state(deskThread));
    assertEquals(ComputerStore.State.RUNNING, state(keptSandbox));
    assertEquals(ComputerStore.State.STOPPED, state(routineRunThread));

    bench.chat.clock.advance(
        ComputerRules.ROUTINE_RUN_KEPT.minus(ComputerRules.IDLE).minusMinutes(1));
    lifecycle.sweep();
    assertEquals(ComputerStore.State.STOPPED, state(routineRunThread));

    bench.chat.clock.advance(Duration.ofMinutes(1));
    lifecycle.sweep();
    assertEquals(ComputerStore.State.GONE, state(routineRunThread));
    assertEquals(ComputerStore.State.STOPPED, state(waitingApprovalThread));
    assertEquals(ComputerStore.State.STOPPED, state(regularStopped));
    assertEquals(ComputerStore.State.STOPPED, state(deskThread));

    bench.chat.clock.advance(Duration.ofDays(5));
    bench.chat.db.execute(
        "INSERT INTO thread_turns"
            + " (thread_id, turn, agent, session, handed_from, handed_to, since, ended_at)"
            + " VALUES (?1, 1, 'claude-code', 's-od', 0, 1, ?2, ?2)",
        ownerDoneActiveThread,
        bench.chat.clock.instant());

    bench.computers.attended.remove(place(externalStop));
    bench.computers.running.put(place(externalStop), false);
    bench.chat.clock.advance(Duration.ofDays(1));
    lifecycle.sweep();
    assertEquals(ComputerStore.State.GONE, state(regularStopped));
    assertEquals(ComputerStore.State.GONE, state(ownerDoneThread));
    assertEquals(ComputerStore.State.STOPPED, state(ownerDoneActiveThread));
    assertEquals(ComputerStore.State.STOPPED, state(reopenedThread));
    assertEquals(ComputerStore.State.STOPPED, state(holdingStopped));
    assertEquals(List.of(ComputerRules.keptNote(ComputerMaker.Why.UNSAVED)), notes(holdingStopped));
    assertEquals(ComputerStore.State.STOPPED, state(deskThread));
    assertEquals(ComputerStore.State.STOPPED, state(waitingApprovalThread));
    assertEquals(ComputerStore.State.RUNNING, state(keptSandbox));
    assertEquals(ComputerStore.State.STOPPED, state(externalStop));

    bench.chat.clock.advance(ComputerRules.IDLE);
    lifecycle.sweep();
    assertEquals(ComputerStore.State.GONE, state(reopenedThread));
    assertEquals(ComputerStore.State.STOPPED, state(ownerDoneActiveThread));

    bench.chat.clock.advance(Duration.ofDays(30));
    lifecycle.sweep();
    assertEquals(ComputerStore.State.STOPPED, state(deskThread));
    assertEquals(ComputerStore.State.STOPPED, state(waitingApprovalThread));
    assertEquals(ComputerStore.State.RUNNING, state(keptSandbox));
    assertEquals(ComputerStore.State.GONE, state(ownerDoneActiveThread));
    assertEquals(ComputerStore.State.GONE, state(externalStop));
    assertEquals(List.of(ComputerRules.keptNote(ComputerMaker.Why.UNSAVED)), notes(holdingStopped));

    routines.update(
        bench.samId,
        deskRoutine.id(),
        new RoutineTypes.UpdateSpec(
            null, null, false, null, null, null, null, null, null, null, null, null, null),
        true);
    lifecycle.sweep();
    assertEquals(ComputerStore.State.GONE, state(deskThread));
  }

  @Test
  void runningOwnerDoneSandboxWithUnsavedWorkIsToldOnceAndRecheckedDaily() {
    var thread = running("th-owner-done-running-keep");
    bench.computers.attended.add(place(thread));
    bench.computers.holdsWork.put(place(thread), ComputerMaker.Why.UNSAVED);
    bench.chat.db.execute(
        "INSERT INTO thread_reads (thread_id, person_id, seq, done_at)"
            + " VALUES (?1, ?2, 1, ?3)"
            + " ON CONFLICT (thread_id, person_id) DO UPDATE SET done_at = excluded.done_at",
        thread,
        bench.samId,
        bench.chat.clock.instant());

    bench.chat.clock.advance(ComputerRules.DONE_KEPT);
    bench.computers.attended.remove(place(thread));
    lifecycle.sweep();
    assertEquals(ComputerStore.State.STOPPED, state(thread));
    assertEquals(List.of(ComputerRules.keptNote(ComputerMaker.Why.UNSAVED)), notes(thread));

    bench.chat.clock.advance(ComputerRules.KEPT_RECHECK);
    lifecycle.sweep();
    assertEquals(ComputerStore.State.STOPPED, state(thread));
    assertEquals(List.of(ComputerRules.keptNote(ComputerMaker.Why.UNSAVED)), notes(thread));

    bench.chat.clock.advance(ComputerRules.DONE_KEPT);
    lifecycle.sweep();
    assertEquals(ComputerStore.State.STOPPED, state(thread));
    assertEquals(List.of(ComputerRules.keptNote(ComputerMaker.Why.UNSAVED)), notes(thread));

    bench.computers.holdsWork.clear();
    bench.chat.clock.advance(ComputerRules.KEPT_RECHECK);
    lifecycle.sweep();
    assertEquals(ComputerStore.State.GONE, state(thread));
  }
}
