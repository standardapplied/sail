/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BusyBoxes;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.Callable;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executor;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * V8 rule 16: a thread's computer stopped and deleted by its owner from the thread, each answered
 * at once and done off the request; a delete only of a stopped computer, after a look at what it
 * holds that finds nothing, or what its owner confirmed losing; and every refusal in its order and
 * words.
 */
class ComputerEndsTest {

  private static final String NOT_OWNER_STOPS = "Only this thread's owner stops its computer.";
  private static final String NOT_OWNER_DELETES = "Only this thread's owner deletes its computer.";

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
   * The owner's stop answers {@code 202} at once with the computer as it stands, its cursor then;
   * the stop runs after, as the box's machinery, and the thread is told it stopped, which frees a
   * place under the owner's cap. Asked again once stopped: {@code 200}, nothing written.
   */
  @Test
  void theOwnersStopAnswersAtOnceAndStopsOffTheRequest() throws Exception {
    var thread = runningThread("th-e1");
    var tom = bench.openStream(bench.tomId);
    bench.drain(tom);
    var events = bench.stores.streamLog().position();
    bench.executor.hold();

    var stopped = stop(thread, "sam");

    assertEquals(202, stopped.statusCode(), stopped.body());
    assertEquals("running", computerOf(stopped).get("state"));
    assertEquals(thread, YamlUtil.parseMap(stopped.body()).get("thread_id"));
    assertEquals(Optional.of(Long.toString(events)), stopped.headers().firstValue("Seq"));
    assertEquals(List.of(), bench.computers.stopped, "nothing is stopped inside the request");

    bench.executor.release();
    bench.executor.quiesce();

    assertEquals(List.of(place(thread)), bench.computers.stopped);
    assertEquals(List.of("stopped"), states(bench.drain(tom), thread));
    var again = stop(thread, "sam");
    assertEquals(200, again.statusCode(), again.body());
    assertEquals("stopped", computerOf(again).get("state"));
    assertEquals(
        bench.stores.streamLog().position(),
        Long.parseLong(again.headers().firstValue("Seq").orElseThrow()));
  }

  /** Each refusal of a stop, in its order and words; none stops anything or writes. */
  @Test
  void everyRefusalOfAStopInItsOrderAndWords() throws Exception {
    var running = runningThread("th-e2");
    var bare = plainThread("th-e2b");
    var restricted =
        bench
            .stores
            .threads()
            .createThread(
                bench.samId,
                bench.acmeChannel.id(),
                "th-e2r",
                "Mine",
                "Hi",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value()
            .id();
    bench.stores.channels().addMember(bench.samId, bench.acmeChannel.id(), bench.adaId);

    assertRefused(404, "not_found", "Thread not found.", stop(restricted, "tom"));
    assertRefused(403, "forbidden", NOT_OWNER_STOPS, stop(running, "tom"));
    assertRefused(403, "forbidden", NOT_OWNER_STOPS, stop(running, "ada"));
    assertRefused(
        403,
        "read_only_credential",
        "This credential is read-only.",
        http.send("POST", path(running, ":stop"), viewerToken(), null));
    assertEquals(
        422,
        http.send("POST", path(running, ":stop"), http.tokenFor("sam"), Map.of("x", 1))
            .statusCode());
    assertEquals(
        422,
        http.send("POST", path(running, ":stop") + "?x=1", http.tokenFor("sam"), null)
            .statusCode());
    assertRefused(409, "conflict", "This thread has no computer to stop.", stop(bare, "sam"));

    bench.executor.hold();
    start(bare);
    assertRefused(
        409,
        "conflict",
        "This thread's computer is starting: stop it once it runs.",
        stop(bare, "sam"));
    bench.computers.failure = new IllegalArgumentException("The pool is full.");
    bench.executor.release();
    bench.executor.quiesce();
    bench.computers.failure = null;
    var events = bench.stores.streamLog().position();
    assertRefused(
        409,
        "conflict",
        "This thread's computer could not start, so it is not running.",
        stop(bare, "sam"));

    openTurn(running);
    assertRefused(409, "conflict", ComputerEnds.TURN_OPEN, stop(running, "sam"));
    bench.chat.db.execute("UPDATE thread_turns SET ended_at = 1 WHERE thread_id = ?1", running);

    goneFromIncus(running);
    assertRefused(409, "conflict", ThreadComputers.GONE, stop(running, "sam"));
    assertEquals(List.of(), bench.computers.stopped);
    assertEquals(events, bench.stores.streamLog().position(), "no refusal writes");
  }

  /**
   * A stop asked while the computer changed before it ran (a stop outside, say), or one that fails,
   * stops nothing more and tells the thread its computer as it is, so whoever waits on the stop is
   * told; a turn opened since is not cut short either.
   */
  @Test
  void aStopThatFindsItChangedOrFailsTellsTheComputerAsItIs() throws Exception {
    var changed = runningThread("th-e3");
    var failing = runningThread("th-e3f");
    var turning = runningThread("th-e3t");
    var tom = bench.openStream(bench.tomId);
    bench.drain(tom);
    bench.executor.hold();
    assertEquals(202, stop(changed, "sam").statusCode());
    assertEquals(202, stop(failing, "sam").statusCode());
    assertEquals(202, stop(turning, "sam").statusCode());
    bench
        .stores
        .computers()
        .moved(changed, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    openTurn(turning);
    bench.computers.failure = new IllegalStateException("incus stop failed");

    bench.executor.release();
    bench.executor.quiesce();

    bench.computers.failure = null;
    var deliveries = bench.drain(tom);
    assertEquals(List.of("stopped", "stopped"), states(deliveries, changed), "moved, then told");
    assertEquals(List.of("running"), states(deliveries, failing));
    assertEquals(List.of("running"), states(deliveries, turning));
    assertEquals(List.of(), bench.computers.stopped);
    for (var delivery : deliveries) {
      var obj = (Map<?, ?>) YamlUtil.parseMap(delivery.event().payload()).get("object");
      assertFalse(obj.containsKey("ended"), "shared computer.changed never carries ended");
    }
    var failingRead = YamlUtil.parseMap(readComputer(failing, "sam").body());
    assertEquals(Map.of("verb", "stop", "reason", "incus stop failed"), failingRead.get("ended"));
    var turningRead = YamlUtil.parseMap(readComputer(turning, "sam").body());
    assertEquals(
        Map.of("verb", "stop", "reason", ComputerEnds.TURN_OPEN), turningRead.get("ended"));

    assertEquals(202, stop(failing, "sam").statusCode());
    bench.executor.quiesce();
    assertFalse(
        YamlUtil.parseMap(readComputer(failing, "sam").body()).containsKey("ended"),
        "stopping clears the previous ended reason");
  }

  /**
   * A computer its owner's threads share (rule 9) is stopped from the thread as their workspace, by
   * their id, and frees no place under the cap, which it never held.
   */
  @Test
  void aSharedComputerIsStoppedAsItsOwnersWorkspace() throws Exception {
    var thread = plainThread("th-e4");
    bench.share(thread, "try");

    assertEquals(202, stop(thread, "sam").statusCode());
    bench.executor.quiesce();

    assertEquals(List.of(new ComputerMaker.Place("acme", "try")), bench.computers.stopped);
    assertEquals(
        ComputerStore.State.STOPPED,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());
  }

  /**
   * The look at a stopped computer answers what each repository holds by name and count, whether
   * its owner's threads share it, and the word that confirms losing it; a look that cannot be made
   * says why. It is the owner's alone, of a stopped computer alone, and starts nothing the thread
   * is told of.
   */
  @Test
  void theLookAnswersWhatItHoldsAndTheWordThatConfirmsIt() throws Exception {
    var thread = stoppedThread("th-e5");
    bench.computers.holdings.put(place(thread), holdingWork());
    var events = bench.stores.streamLog().position();

    var looked = holdings(thread, "sam");

    assertEquals(200, looked.statusCode(), looked.body());
    var since = bench.stores.threads().thread(bench.samId, thread).value().computer().since();
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "thread_id",
            thread,
            "computer",
            Map.of(
                "kind",
                "workspace",
                "state",
                "stopped",
                "template_version",
                "v1",
                "since",
                DateTimeUtils.format(since)),
            "shared",
            false,
            "repositories",
            List.of(
                Map.of(
                    "path",
                    "workspace/app",
                    "uncommitted",
                    Map.of("shown", List.of("src/a.txt"), "count", 3),
                    "unpushed",
                    Map.of("shown", List.of("abc1234 Fix the upload"), "count", 1)),
                Map.of("path", "workspace/docs", "missing", true)),
            "confirm",
            holdingWork().confirm(since)),
        YamlUtil.parseMap(looked.body()));
    assertEquals(Optional.of(Long.toString(events)), looked.headers().firstValue("Seq"));
    assertEquals(events, bench.stores.streamLog().position(), "a look tells the thread nothing");

    bench.computers.holdings.put(place(thread), Holdings.unreadFor("Incus did not answer."));
    var unread = YamlUtil.parseMap(holdings(thread, "sam").body());
    assertEquals(List.of(), unread.get("repositories"));
    assertEquals("Incus did not answer", unread.get("unread"));

    assertRefused(403, "forbidden", NOT_OWNER_DELETES, holdings(thread, "tom"));
    assertRefused(
        403,
        "read_only_credential",
        "This credential is read-only.",
        http.send("GET", path(thread, "/holdings"), viewerToken(), null));
    assertEquals(
        422,
        http.send("GET", path(thread, "/holdings") + "?x=1", http.tokenFor("sam"), null)
            .statusCode());
    assertRefused(
        409, "conflict", ComputerEnds.STOP_FIRST, holdings(runningThread("th-e5r"), "sam"));
    assertEquals(List.of(place(thread), place(thread)), bench.computers.looked);
  }

  /**
   * A delete of a stopped computer that holds nothing needs no confirmation: {@code 202} at once,
   * the delete after, the thread told it has none.
   */
  @Test
  void aCleanStoppedComputerIsDeletedOffTheRequest() throws Exception {
    var thread = stoppedThread("th-e6");
    var tom = bench.openStream(bench.tomId);
    bench.drain(tom);
    bench.executor.hold();

    var deleted = delete(thread, "sam", null);

    assertEquals(202, deleted.statusCode(), deleted.body());
    assertEquals("stopped", computerOf(deleted).get("state"));
    assertEquals(List.of(), bench.computers.deleted, "nothing is deleted inside the request");
    bench.executor.release();
    bench.executor.quiesce();
    assertEquals(List.of(place(thread)), bench.computers.deleted);
    assertEquals(List.of("none"), states(bench.drain(tom), thread));
    assertFalse(
        bench.stores.threads().thread(bench.samId, thread).value().computer().present(),
        "the thread has no computer: its next start makes one");
  }

  /**
   * A computer that holds work is deleted only with the word its look answered: refused without it,
   * naming what it holds; refused with a word from a look before the computer started again, or
   * before what it holds changed, naming what it holds now; deleted with the word of the look as it
   * is.
   */
  @Test
  void aComputerThatHoldsWorkIsDeletedOnlyWithItsOwnersConfirmation() throws Exception {
    var thread = stoppedThread("th-e7");
    bench.computers.holdings.put(place(thread), holdingWork());
    var said =
        "workspace/app holds 3 uncommitted changes and 1 unpushed commit; workspace/docs is not in"
            + " it";

    assertRefused(
        409,
        "workspace_holds_work",
        "This thread's computer is not deleted: "
            + said
            + ". Delete Computer in the thread shows what it holds and deletes it once you"
            + " confirm.",
        delete(thread, "sam", null));
    var looked = YamlUtil.parseMap(holdings(thread, "sam").body()).get("confirm").toString();

    bench.chat.clock.advance(Duration.ofMinutes(1));
    restart(thread);
    assertRefused(
        409,
        "workspace_holds_work",
        "This thread's computer is not deleted: what it holds changed since you looked. Now "
            + said
            + ". Delete Computer in the thread looks again.",
        delete(thread, "sam", looked));
    var again = YamlUtil.parseMap(holdings(thread, "sam").body()).get("confirm").toString();
    bench.computers.holdings.put(
        place(thread),
        new Holdings(
            List.of(
                new Holdings.Repository(
                    "workspace/app", false, listed(), listed("draft.md"), listed(), listed(), "")),
            Optional.empty()));
    assertEquals(
        409, delete(thread, "sam", again).statusCode(), "what it holds changed since the look");
    assertEquals(
        422,
        http.send("POST", path(thread, ":delete"), http.tokenFor("sam"), Map.of("x", 1))
            .statusCode());
    assertEquals(
        422,
        http.send("POST", path(thread, ":delete"), http.tokenFor("sam"), Map.of("confirm", 1))
            .statusCode());
    assertEquals(List.of(), bench.computers.deleted);

    var confirmed = YamlUtil.parseMap(holdings(thread, "sam").body()).get("confirm").toString();
    assertEquals(202, delete(thread, "sam", confirmed).statusCode());
    bench.executor.quiesce();
    assertEquals(List.of(place(thread)), bench.computers.deleted);
  }

  /** Sail could not look: the refusal says why, and the owner's word for that deletes it. */
  @Test
  void aComputerSailCouldNotLookAtIsDeletedOnlyWithItsOwnersConfirmation() throws Exception {
    var thread = stoppedThread("th-e8");
    bench.computers.holdings.put(place(thread), Holdings.unreadFor("Incus did not answer."));

    assertRefused(
        409,
        "workspace_holds_work",
        "This thread's computer is not deleted: Sail could not look at what it holds (Incus did"
            + " not answer). Delete Computer in the thread shows what it holds and deletes it once"
            + " you confirm.",
        delete(thread, "sam", null));
    bench.computers.holdings.put(place(thread), Holdings.unreadFor("git could not read app"));
    var confirm = YamlUtil.parseMap(holdings(thread, "sam").body()).get("confirm").toString();
    bench.computers.holdings.put(place(thread), Holdings.unreadFor("Incus timed out"));

    assertEquals(
        202, delete(thread, "sam", confirm).statusCode(), "unread is unread, whatever why");
    bench.executor.quiesce();
    assertEquals(List.of(place(thread)), bench.computers.deleted);
  }

  /** Each refusal of a delete and of its look, in its order and words; none deletes anything. */
  @Test
  void everyRefusalOfADeleteInItsOrderAndWords() throws Exception {
    var running = runningThread("th-e9");
    var bare = plainThread("th-e9b");
    var failed = plainThread("th-e9f");
    bench.computers.failure = new IllegalArgumentException("The pool is full.");
    start(failed);
    bench.executor.quiesce();
    bench.computers.failure = null;

    assertRefused(403, "forbidden", NOT_OWNER_DELETES, delete(running, "tom", null));
    assertRefused(409, "conflict", ComputerEnds.STOP_FIRST, delete(running, "sam", null));
    assertRefused(
        409, "conflict", "This thread has no computer to delete.", delete(bare, "sam", null));
    assertRefused(409, "conflict", ThreadComputers.COULD_NOT_START, delete(failed, "sam", null));
    bench.executor.hold();
    var starting = plainThread("th-e9s");
    start(starting);
    assertRefused(
        409,
        "conflict",
        "This thread's computer is starting: stop it once it runs, then delete it.",
        delete(starting, "sam", null));
    bench.executor.release();
    bench.executor.quiesce();

    var stopped = stoppedThread("th-e9x");
    bench.computers.running.put(place(stopped), true);
    assertRefused(
        409,
        "conflict",
        ComputerEnds.STOP_FIRST,
        delete(stopped, "sam", null),
        "Incus says it runs though the thread was told it stopped");
    bench.computers.running.remove(place(stopped));
    assertRefused(409, "conflict", ThreadComputers.GONE, delete(stopped, "sam", null));
    goneFromIncus(stopped);
    assertRefused(409, "conflict", ThreadComputers.GONE, holdings(stopped, "sam"));
    assertEquals(List.of(), bench.computers.deleted);
  }

  /**
   * A delete answered while the computer is started before it runs (its owner's Start, say) is not
   * done, and the thread is told its computer as it is; one that fails is told so too.
   */
  @Test
  void aDeleteThatFindsItStartedOrFailsDeletesNothing() throws Exception {
    var started = stoppedThread("th-e10");
    var failing = stoppedThread("th-e10f");
    var tom = bench.openStream(bench.tomId);
    bench.drain(tom);
    bench.executor.hold();
    assertEquals(202, delete(started, "sam", null).statusCode());
    assertEquals(202, delete(failing, "sam", null).statusCode());
    start(started);
    bench.computers.onAsked =
        () -> {
          throw new IllegalStateException("incus delete failed");
        };

    bench.executor.release();
    bench.executor.quiesce();

    bench.computers.onAsked = () -> {};
    var deliveries = bench.drain(tom);
    assertEquals(List.of("starting", "starting", "running"), states(deliveries, started));
    assertEquals(List.of("stopped"), states(deliveries, failing));
    assertEquals(List.of(), bench.computers.deleted);
    var failingRead = YamlUtil.parseMap(readComputer(failing, "sam").body());
    assertEquals(
        Map.of("verb", "delete", "reason", "incus delete failed"), failingRead.get("ended"));
    assertFalse(
        YamlUtil.parseMap(readComputer(started, "sam").body()).containsKey("ended"),
        "a computer that moved to running clears ended");
  }

  /**
   * The delete off the request looks once more, under the workspace's lock it deletes under: what
   * the computer holds now, changed since the request's look (another thread that shares it ran in
   * it meanwhile, say), is not what its owner confirmed, so nothing is deleted, the thread is told
   * its computer as it is, and the server's log says why in a line, no unexpected failure. A
   * computer its owner's threads share is deleted, once confirmed, as their workspace.
   */
  @Test
  void aDeleteLooksAgainAsItDeletesAndASharedComputerIsDeletedAsItsOwnersWorkspace()
      throws Exception {
    var thread = stoppedThread("th-e13");
    var tom = bench.openStream(bench.tomId);
    bench.drain(tom);
    bench.executor.hold();
    assertEquals(202, delete(thread, "sam", null).statusCode(), "it held nothing when asked");
    bench.computers.holdings.put(place(thread), holdingWork());
    var err = new ByteArrayOutputStream();
    var before = System.err;
    System.setErr(new PrintStream(err, true, StandardCharsets.UTF_8));
    try {
      bench.executor.release();
      bench.executor.quiesce();
    } finally {
      System.setErr(before);
    }
    assertEquals(List.of(), bench.computers.deleted);
    assertEquals(
        "[thread-computers] "
            + thread
            + ": left as it is: Workspace "
            + place(thread).workspace()
            + " of acme holds what its owner did not confirm losing.",
        err.toString(StandardCharsets.UTF_8).strip());
    assertEquals(List.of("stopped"), states(bench.drain(tom), thread));

    var shared = plainThread("th-e13s");
    bench.share(shared, "try");
    bench.chat.db.execute(
        "UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", shared);
    var try_ = new ComputerMaker.Place("acme", "try");
    bench.computers.running.put(try_, false);
    var looked = YamlUtil.parseMap(holdings(shared, "sam").body());
    assertEquals(true, looked.get("shared"));
    assertEquals(202, delete(shared, "sam", looked.get("confirm").toString()).statusCode());
    bench.executor.quiesce();
    assertEquals(List.of(try_), bench.computers.deleted);
  }

  /**
   * A lifecycle pass that read Incus while a look had the stopped computer started for it, and
   * reached the thread once the look let it go, leaves the computer as it is: the thread is not
   * told it runs, its state's instant does not move, and the word the look answered still deletes
   * it.
   */
  @Test
  void aPassThatReadIncusDuringALookLeavesTheComputerItLookedAt() throws Exception {
    var thread = stoppedThread("th-e16");
    var since = computer(thread).since();
    bench.turns.start(Duration.ofMinutes(5));
    var tom = bench.openStream(bench.tomId);
    bench.drain(tom);
    var started = new CountDownLatch(1);
    var read = new CountDownLatch(1);
    bench.computers.onAsked = startedFor(place(thread), started, read);
    var answer = new AtomicReference<HttpResponse<String>>();
    var look = Thread.ofVirtual().start(() -> answer.set(sent(() -> holdings(thread, "sam"))));
    started.await();
    bench.computers.onSeen =
        () -> {
          read.countDown();
          joined(look);
        };

    bench.computersPass().run();

    assertEquals(ComputerStore.State.STOPPED, computer(thread).state());
    assertEquals(since, computer(thread).since());
    assertEquals(List.of(), states(bench.drain(tom), thread), "nothing is told");
    bench.computers.onAsked = () -> {};
    var confirm = YamlUtil.parseMap(answer.get().body()).get("confirm").toString();
    assertEquals(202, delete(thread, "sam", confirm).statusCode());
    bench.executor.quiesce();
    assertEquals(List.of(place(thread)), bench.computers.deleted);
  }

  /**
   * The same of the look a delete makes again off the request: a pass that read Incus while it had
   * the computer started, finding it holds what was not confirmed, leaves it stopped.
   */
  @Test
  void aPassThatReadIncusDuringADeletesLookLeavesTheComputerItLeft() throws Exception {
    var thread = stoppedThread("th-e18");
    var since = computer(thread).since();
    bench.turns.start(Duration.ofMinutes(5));
    bench.executor.hold();
    assertEquals(202, delete(thread, "sam", null).statusCode(), "it held nothing when asked");
    bench.computers.holdings.put(place(thread), holdingWork());
    var started = new CountDownLatch(1);
    var read = new CountDownLatch(1);
    bench.computers.onAsked = startedFor(place(thread), started, read);
    var job = Thread.ofVirtual().start(bench.executor::release);
    started.await();
    bench.computers.onSeen =
        () -> {
          read.countDown();
          joined(job);
        };

    bench.computersPass().run();

    assertEquals(List.of(), bench.computers.deleted);
    assertEquals(ComputerStore.State.STOPPED, computer(thread).state());
    assertEquals(since, computer(thread).since());
  }

  /**
   * A pass that reads Incus and decides while a look has a shared computer started for one thread
   * leaves the owner's other threads that use it as they are, whose locks the look does not hold.
   */
  @Test
  void aPassThatReadIncusDuringALookLeavesTheThreadsThatShareIt() throws Exception {
    var looking = plainThread("th-e17");
    var other = plainThread("th-e17o");
    for (var thread : List.of(looking, other)) {
      bench.share(thread, "try");
      bench.chat.db.execute(
          "UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", thread);
    }
    var try_ = new ComputerMaker.Place("acme", "try");
    bench.computers.running.put(try_, false);
    bench.turns.start(Duration.ofMinutes(5));
    var started = new CountDownLatch(1);
    var done = new CountDownLatch(1);
    bench.computers.onAsked = startedFor(try_, started, done);
    var look = Thread.ofVirtual().start(() -> sent(() -> holdings(looking, "sam")));
    started.await();

    bench.computersPass().run();
    done.countDown();
    look.join();

    assertEquals(ComputerStore.State.STOPPED, computer(other).state());
    assertEquals(ComputerStore.State.STOPPED, computer(looking).state());
  }

  /**
   * As a look of {@code place} is asked: started for it, said by {@code started}, then stopped
   * again once {@code done} says what was to happen meanwhile did.
   */
  private Runnable startedFor(
      ComputerMaker.Place place, CountDownLatch started, CountDownLatch done) {
    return () -> {
      bench.computers.running.put(place, true);
      started.countDown();
      try {
        done.await();
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
      }
      bench.computers.running.put(place, false);
    };
  }

  private static void joined(Thread thread) {
    try {
      thread.join();
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    }
  }

  private static <T> T sent(Callable<T> request) {
    try {
      return request.call();
    } catch (Exception failed) {
      throw new IllegalStateException(failed);
    }
  }

  private ThreadStore.Computer computer(String thread) {
    return bench.stores.threads().thread(bench.samId, thread).value().computer();
  }

  /**
   * The look reads the thread's computer again under its lock: one whose state moved since the
   * request read it (a start and a stop meanwhile) is not looked at, and the owner is asked to ask
   * again; whose it is was decided as it was asked, once a look. Whether the owner may enter it is
   * Access's word, as their start's.
   */
  @Test
  void theLookReadsTheComputerAgainUnderTheLockAndAccessDecidesIt() throws Exception {
    var thread = stoppedThread("th-e11");
    var asked = new AtomicInteger();
    var ends =
        ends(
            (owner, project, workspace, threadId) -> {
              if (asked.getAndIncrement() == 0) {
                bench.chat.clock.advance(Duration.ofSeconds(1));
                restart(thread);
              }
              return true;
            });

    var changed =
        assertThrows(
            MessagingConflictException.class,
            () -> Actor.call(sam(), () -> ends.holdings(bench.samId, thread)));
    assertEquals("This thread's computer changed meanwhile: ask again.", changed.getMessage());
    assertEquals(List.of(), bench.computers.looked);
    Actor.call(sam(), () -> ends.holdings(bench.samId, thread));
    assertEquals(List.of(place(thread)), bench.computers.looked);
    assertEquals(2, asked.get(), "one look asks whose the computer is once");

    var shared = plainThread("th-e11s");
    bench.share(shared, "try");
    var scoped =
        new Actor("sam", Role.MEMBER, Actor.Lane.API).withScope(ProjectScope.of(List.of("beta")));
    var refused =
        assertThrows(
            ApiException.class,
            () -> Actor.call(scoped, () -> ends((o, p, w, t) -> true).stop(bench.samId, shared)));
    assertEquals("This channel has no Environment yet.", refused.getMessage());
  }

  /**
   * A stop interrupted off the request keeps the interrupt on its thread and tells the computer as
   * it is.
   */
  @Test
  void anInterruptedStopKeepsTheInterruptAndTellsTheComputerAsItIs() throws Exception {
    var thread = runningThread("th-e14");
    var kept = new AtomicBoolean();
    var ends =
        ends(
            starts(),
            (owner, project, workspace, threadId) -> true,
            task -> {
              var off =
                  Thread.ofVirtual()
                      .start(
                          () -> {
                            task.run();
                            kept.set(Thread.currentThread().isInterrupted());
                          });
              try {
                off.join();
              } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
              }
            });
    bench.computers.failure = new InterruptedException("stopping");
    var events = bench.stores.streamLog().position();

    Actor.call(sam(), () -> ends.stop(bench.samId, thread));

    bench.computers.failure = null;
    assertTrue(kept.get(), "the interrupt is kept");
    assertEquals(events + 1, bench.stores.streamLog().position(), "told as it is");
    assertEquals(
        ComputerStore.State.RUNNING,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());
  }

  /**
   * A look never outwaits its client: with the thread's lock held (a make, say), it is answered
   * busy once it waited its bound, before the lock is let go; with the workspace's lock held (a
   * stop or delete on the box), busy too, in the same words.
   */
  @Test
  void aLookWithItsLockHeldIsAnsweredBusyAndWaitsNoLonger() throws Exception {
    var thread = stoppedThread("th-e15");
    var starts = starts();
    var ends = ends(starts, (owner, project, workspace, threadId) -> true, bench.executor);
    var held = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var holder =
        Thread.ofVirtual()
            .start(
                () ->
                    starts.exclusive(
                        thread,
                        () -> {
                          held.countDown();
                          try {
                            release.await();
                          } catch (InterruptedException interrupted) {
                            Thread.currentThread().interrupt();
                          }
                        }));
    held.await();

    var busy =
        assertThrows(
            MessagingConflictException.class,
            () -> Actor.call(sam(), () -> ends.holdings(bench.samId, thread)));

    assertEquals("This thread's computer is busy: look again in a moment.", busy.getMessage());
    assertEquals(1, release.getCount(), "answered while the lock was still held");
    release.countDown();
    holder.join();
    assertEquals(List.of(), bench.computers.looked);

    Thread.currentThread().interrupt();
    var interrupted =
        assertThrows(MessagingConflictException.class, () -> starts.underLock(thread, () -> 1));
    assertTrue(Thread.interrupted(), "an interrupted wait keeps its interrupt");
    assertEquals(busy.getMessage(), interrupted.getMessage());

    bench.computers.lookFailure = BusyBoxes.creating();
    assertRefused(
        409,
        "conflict",
        "This thread's computer is busy: look again in a moment.",
        holdings(thread, "sam"));
    bench.computers.lookFailure = null;
  }

  /** A server with no turns stops, looks at and deletes nothing, after the thread's own gates. */
  @Test
  void aServerWithNoTurnsStopsAndDeletesNoComputer() {
    var thread = plainThread("th-e12");
    var none = MessagingRouter.Turns.none(bench.stores);
    assertThrows(MessagingRefusedException.class, () -> none.computers().stop(bench.tomId, thread));
    assertThrows(
        MessagingRefusedException.class, () -> none.computers().holdings(bench.tomId, thread));
    assertThrows(
        MessagingNotFoundException.class,
        () -> none.computers().delete(bench.samId, "00000000-0000-7000-8000-00000000dead", null));
    for (var asked :
        List.<Runnable>of(
            () -> none.computers().stop(bench.samId, thread),
            () -> none.computers().holdings(bench.samId, thread),
            () -> none.computers().delete(bench.samId, thread, null))) {
      assertEquals(
          "This server makes no computers.",
          assertThrows(ApiException.class, asked::run).getMessage());
    }
  }

  /**
   * What a look found, in words: each repository's clauses, counted in the singular and the plural,
   * a missing one, work it holds of no kind it names, and why it could not be seen.
   */
  @Test
  void whatALookFoundIsSaidInWords() {
    var all =
        new Holdings(
            List.of(
                new Holdings.Repository(
                    ".",
                    false,
                    listed("a", "b"),
                    listed("c"),
                    listed("s1", "s2"),
                    listed("x y"),
                    "")),
            Optional.empty());
    assertEquals(
        ". holds 2 uncommitted changes, 1 untracked file, 2 stashes and 1 unpushed commit",
        all.said());
    var one =
        new Holdings(
            List.of(
                new Holdings.Repository(
                    "app", false, listed(), listed("a", "b"), listed("s"), listed(), "")),
            Optional.empty());
    assertEquals("app holds 2 untracked files and 1 stash", one.said());
    var bare =
        new Holdings(
            List.of(
                new Holdings.Repository("app", false, listed(), listed(), listed(), listed(), "")),
            Optional.empty());
    assertEquals("app holds work no remote has", bare.said());
    assertEquals(Optional.of("the look failed"), Holdings.unreadFor(" the look failed. ").unread());
    assertEquals(Optional.of(""), Holdings.unreadFor(null).unread());
    assertTrue(new Holdings(List.of(), Optional.empty()).nothing());
    assertFalse(Holdings.unreadFor("x").nothing());
    var since = Instant.parse("2026-12-14T10:00:00Z");
    assertEquals(all.confirm(since), all.confirm(since));
    assertNotEquals(all.confirm(since), all.confirm(since.plusMillis(1)));
    assertNotEquals(one.confirm(since), bare.confirm(since));
  }

  /**
   * The notes a kept computer leaves in its thread send its owner to the thread, never Workspaces.
   */
  @Test
  void theKeptNotesSendTheOwnerToTheThread() {
    assertEquals(
        List.of(
            "This thread's computer is kept: it holds work that is not pushed or committed. Push"
                + " or discard it, or delete the computer from this thread.",
            "This thread's computer is kept: a repository its Environment names is not in it, so"
                + " Sail cannot tell what it holds. Delete the computer from this thread once"
                + " nothing in it is needed.",
            "This thread's computer is kept: Sail could not look at what it holds, and looks again"
                + " in a day. Delete the computer from this thread once nothing in it is needed."),
        List.of(
            ComputerRules.keptNote(ComputerMaker.Why.UNSAVED),
            ComputerRules.keptNote(ComputerMaker.Why.MISSING),
            ComputerRules.keptNote(ComputerMaker.Why.UNREAD)));
  }

  private static Holdings holdingWork() {
    return new Holdings(
        List.of(
            new Holdings.Repository(
                "workspace/app",
                false,
                new Holdings.Listed(List.of("src/a.txt"), 3),
                listed(),
                listed(),
                listed("abc1234 Fix the upload"),
                ""),
            new Holdings.Repository(
                "workspace/docs", true, listed(), listed(), listed(), listed(), "")),
        Optional.empty());
  }

  private static Holdings.Listed listed(String... shown) {
    return new Holdings.Listed(List.of(shown), shown.length);
  }

  private ComputerEnds ends(ThreadTurns.WorkspaceHolder holder) {
    return ends(starts(), holder, bench.executor);
  }

  /** Stops and deletes over {@code starts}, their own lifecycle told of each look. */
  private ComputerEnds ends(
      ComputerStarts starts, ThreadTurns.WorkspaceHolder holder, Executor executor) {
    return new ComputerEnds(
        bench.stores.computers(),
        bench.computers,
        starts,
        new ComputerLifecycle(bench.stores.computers(), bench.computers, starts, bench.chat.clock),
        holder,
        executor);
  }

  private ComputerStarts starts() {
    return new ComputerStarts(
        bench.stores.computers(),
        bench.computers,
        bench.computers.machines().people(),
        ComputerRules.RUNNING_CAP,
        bench.executor,
        bench.turns::wake,
        () -> false);
  }

  private Actor sam() {
    return new Actor("sam", Role.MEMBER, Actor.Lane.API);
  }

  /** Thread {@code thread}'s stopped computer started and stopped again: its state moved twice. */
  private void restart(String thread) {
    var computers = bench.stores.computers();
    computers.moved(thread, ComputerStore.State.STOPPED, ComputerStore.State.RUNNING);
    computers.moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
  }

  private void openTurn(String thread) {
    bench.chat.db.execute(
        "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to, since)"
            + " VALUES (?1, 1, 'claude-code', 's1', 0, 0, 0)",
        thread);
  }

  /** Incus lists thread {@code thread}'s computer as another person's now. */
  private void goneFromIncus(String thread) {
    bench.chat.incus.onOk(
        "incus list --format json",
        "["
            + ChatBench.workspace(
                ThreadBench.computerOf(thread),
                "tom",
                bench.chat.fdes.byHandle("tom").orElseThrow().id())
            + "]");
  }

  private String plainThread(String clientId) {
    return bench
        .stores
        .threads()
        .createThread(
            bench.samId,
            bench.acmeChannel.id(),
            clientId,
            "T " + clientId,
            "Hi",
            ThreadStore.Visibility.CHANNEL,
            List.of())
        .value()
        .id();
  }

  private String runningThread(String clientId) throws Exception {
    var thread = plainThread(clientId);
    start(thread);
    bench.executor.quiesce();
    assertEquals(
        ComputerStore.State.RUNNING,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());
    return thread;
  }

  private String stoppedThread(String clientId) throws Exception {
    var thread = runningThread(clientId);
    assertEquals(202, stop(thread, "sam").statusCode());
    bench.executor.quiesce();
    bench.computers.stopped.clear();
    return thread;
  }

  private HttpResponse<String> readComputer(String thread, String handle) throws Exception {
    return http.send("GET", path(thread, ""), http.tokenFor(handle), null);
  }

  private void start(String thread) throws Exception {
    assertEquals(
        202, http.send("POST", path(thread, ":start"), http.tokenFor("sam"), null).statusCode());
  }

  private HttpResponse<String> stop(String thread, String handle) throws Exception {
    return http.send("POST", path(thread, ":stop"), http.tokenFor(handle), null);
  }

  private HttpResponse<String> holdings(String thread, String handle) throws Exception {
    return http.send("GET", path(thread, "/holdings"), http.tokenFor(handle), null);
  }

  private HttpResponse<String> delete(String thread, String handle, String confirm)
      throws Exception {
    return http.send(
        "POST",
        path(thread, ":delete"),
        http.tokenFor(handle),
        confirm == null ? null : Map.of("confirm", confirm));
  }

  private static String path(String thread, String rest) {
    return "/v1/threads/" + thread + "/computer" + rest;
  }

  private static ComputerMaker.Place place(String thread) {
    return new ComputerMaker.Place("acme", ThreadBench.computerOf(thread));
  }

  private String viewerToken() {
    return new TokenStore(bench.chat.db)
        .create("tok-sam-viewer", "viewer", bench.samId, null)
        .token();
  }

  private static Map<?, ?> computerOf(HttpResponse<String> answer) {
    return (Map<?, ?>) YamlUtil.parseMap(answer.body()).get("computer");
  }

  private static Map<?, ?> errorOf(HttpResponse<String> answer) {
    return (Map<?, ?>) YamlUtil.parseMap(answer.body()).get("error");
  }

  private static void assertRefused(
      int status, String code, String words, HttpResponse<String> answer) {
    assertRefused(status, code, words, answer, "");
  }

  private static void assertRefused(
      int status, String code, String words, HttpResponse<String> answer, String why) {
    assertEquals(status, answer.statusCode(), why + " " + answer.body());
    assertEquals(
        List.of(code, words),
        List.of(errorOf(answer).get("code"), errorOf(answer).get("message")),
        why);
  }

  private static List<String> states(List<StreamConnection.Delivery> deliveries, String threadId) {
    return deliveries.stream()
        .filter(delivery -> delivery.event() != null)
        .filter(delivery -> delivery.event().type() == StreamLog.EventType.COMPUTER_CHANGED)
        .filter(delivery -> threadId.equals(delivery.event().threadId()))
        .map(
            delivery ->
                ((Map<?, ?>) YamlUtil.parseMap(delivery.event().payload()).get("object"))
                    .get("state")
                    .toString())
        .toList();
  }
}
