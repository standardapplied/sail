/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.store.ComputerStore;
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
            woken -> {});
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
    bench.computers.inUse.add(place(held));

    bench.chat.clock.advance(ComputerRules.IDLE.minusMinutes(1));
    lifecycle.sweep();
    assertEquals(List.of(), bench.computers.stopped);
    bench.computers.inUse.clear();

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
    bench
        .stores
        .computers()
        .moved(stopped, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    bench.computers.running.put(place(stopped), false);
    bench.chat.clock.advance(ComputerRules.DONE_KEPT);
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
    bench.computers.inUse.add(place(done));
    lifecycle.sweep();
    assertEquals(List.of(), bench.computers.retired);
    bench.computers.inUse.clear();

    bench.chat.clock.advance(Duration.ofMinutes(1));
    lifecycle.sweep();
    lifecycle.sweep();

    assertEquals(List.of(place(done), place(dropped), place(holding)), bench.computers.retired);
    assertEquals(ComputerStore.State.GONE, state(done));
    assertEquals(ComputerStore.State.GONE, state(dropped));
    assertEquals(ComputerStore.State.STOPPED, state(holding), "kept, stopped");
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
}
