/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.Task;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.security.SecureRandom;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.Random;
import java.util.TreeMap;
import java.util.stream.LongStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Seeded, single-threaded model test of tasks and the channel board ({@link TaskStore}, {@link
 * StreamHub}, {@link StreamConnection}) across 4 people with 2 devices each, channel-visible and
 * restricted threads, and an independent rule oracle ({@link TaskBoardOracle}). Every failure
 * prints its seed and operations ({@code -Dsail.task-model.seed=<seed>}).
 */
class TaskBoardModelTest {

  private static final int PEOPLE = 4;
  private static final int DEVICES_PER_PERSON = 2;
  private static final int OPS = 35;
  private static final Instant START = Instant.parse("2026-12-08T12:00:00.000Z");
  private static final List<Task.Stage> STAGES = List.of(Task.Stage.values());
  private static final List<TaskStore.Claimer> CLAIMERS = List.of(TaskStore.Claimer.values());
  private static final List<Long> PINNED = LongStream.rangeClosed(1, 500).boxed().toList();

  private static final List<String> EVERY_PATH =
      List.of(
          "claim",
          "claim retry",
          "drop refused while waited for",
          "lapse",
          "move to done",
          "move to dropped",
          "move to in_review",
          "move to ready",
          "put",
          "release",
          "remove",
          "renew",
          "reopen refused while waiting for a dropped task",
          "set accountable",
          "set limit",
          "set needs",
          "set waits_for",
          "settle lapse",
          "take over");

  private final TreeMap<String, Integer> walked = new TreeMap<>();
  private Sqlite db;
  private Clock savedClock;
  private int world;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(START, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
  }

  @AfterEach
  void tearDown() {
    db.close();
    DateTimeUtils.clock = savedClock;
  }

  @Test
  void everyInvariantHoldsAcrossAllPinnedSeeds() {
    PINNED.forEach(this::runSeed);

    assertEquals(EVERY_PATH, List.copyOf(walked.keySet()), "paths the store accepted: " + walked);
  }

  @Test
  void everyInvariantHoldsOnFreshRandomSeeds() {
    var seed = Long.getLong("sail.task-model.seed", new SecureRandom().nextLong());
    System.out.println("  [task-model] the random sequence's seed is " + seed);
    for (var round = 0; round < 50; round++) {
      runSeed(seed + round);
    }
  }

  /**
   * A seed is the whole of a run: the operations it makes and the paths the store takes for them do
   * not hang on the ids it mints, so the pinned seeds reach every path on every run.
   */
  @Test
  void aSeedReplaysTheSameOperationsAndPaths() {
    var first = runSeed(PINNED.getLast());
    var firstWalked = new TreeMap<>(walked);
    walked.clear();

    assertEquals(first, runSeed(PINNED.getLast()));
    assertEquals(firstWalked, walked);
  }

  private List<String> runSeed(long seed) {
    var ops = new ArrayList<String>();
    var random = new Random(seed);
    var sim = new World(ops);
    try {
      for (var step = 0; step < OPS; step++) {
        sim.step(random, "step " + step);
      }
      sim.verifyQuiescence();
      return ops;
    } catch (AssertionError | RuntimeException e) {
      throw new AssertionError(
          "seed " + seed + " after:\n  " + String.join("\n  ", ops) + "\n" + e.getMessage(), e);
    } finally {
      sim.close();
      resetDb();
    }
  }

  private void resetDb() {
    db.transaction(
        () -> {
          db.execute("DELETE FROM task_waits");
          db.execute("DELETE FROM thread_tasks");
          db.execute("DELETE FROM messages");
          db.execute("DELETE FROM thread_reads");
          db.execute("DELETE FROM thread_participants");
          db.execute("DELETE FROM threads");
          db.execute("DELETE FROM channel_members");
          db.execute("DELETE FROM channels");
          db.execute("DELETE FROM stream_events");
        });
  }

  private final class World {
    private final List<String> ops;
    private final StreamHub hub = new StreamHub(StreamHub.Limits.DEFAULT);
    private final ManualClock clock = new ManualClock(START, Duration.ofDays(365));
    private final MessagingRouter.Stores stores = MessagingRouter.Stores.open(db, hub, clock);
    private final List<String> people = new ArrayList<>();
    private final List<TaskBoardDevice> devices = new ArrayList<>();
    private final TaskBoardOracle oracle;
    private final String channelId;
    private final String creator;
    private final TreeMap<String, List<String>> seenTokens = new TreeMap<>();
    private final TreeMap<String, String> lastClaimClient = new TreeMap<>();
    private int seq;

    World(List<String> ops) {
      this.ops = ops;
      var w = world++;
      for (var p = 0; p < PEOPLE; p++) {
        var id = stores.fdes().add("t" + w + "p" + p, "P" + p, null, "member").id();
        people.add(id);
      }
      creator = people.getFirst();
      channelId = stores.channels().createChannel(creator, "ch-" + w, "w" + w).value().id();
      oracle = new TaskBoardOracle();
      oracle.addMember(creator);
      for (var p = 1; p < PEOPLE; p++) {
        stores.channels().addMember(creator, channelId, people.get(p));
        oracle.addMember(people.get(p));
      }
      for (var i = 0; i < 3; i++) {
        var owner = people.get(i % PEOPLE);
        var t =
            stores
                .threads()
                .createThread(
                    owner,
                    channelId,
                    "open-" + i,
                    "Open " + i,
                    "hi",
                    ThreadStore.Visibility.CHANNEL,
                    List.of())
                .value();
        oracle.addThread(t.id(), owner, false);
      }
      for (var i = 0; i < 2; i++) {
        var owner = people.get(i);
        var t =
            stores
                .threads()
                .createThread(
                    owner,
                    channelId,
                    "sec-" + i,
                    "Secret " + i,
                    "shh",
                    ThreadStore.Visibility.RESTRICTED,
                    List.of())
                .value();
        oracle.addThread(t.id(), owner, true);
      }
      for (var p = 0; p < PEOPLE; p++) {
        for (var d = 0; d < DEVICES_PER_PERSON; d++) {
          var dev = new TaskBoardDevice("p" + p + "-d" + d, people.get(p));
          devices.add(dev);
          if (d == 0) {
            dev.connect(stores);
          }
        }
      }
    }

    void step(Random random, String when) {
      var ranLapse = false;
      switch (random.nextInt(18)) {
        case 0, 1 -> putOnBoardOrEdit(random);
        case 2 -> changeAccountable(random);
        case 3 -> changeNeeds(random);
        case 4 -> changeWaitsFor(random);
        case 5 -> changeLimit(random);
        case 6 -> changeStage(random);
        case 7 -> claimTask(random, false);
        case 8 -> retryClaim(random);
        case 9 -> renewClaim(random);
        case 10 -> releaseClaim(random);
        case 11 -> claimTask(random, true);
        case 12 -> removeTask(random);
        case 13 -> advanceClock(random);
        case 16 -> {
          runLapse();
          ranLapse = true;
        }
        case 14 -> postMessage(random);
        case 15 -> toggleRestrictedParticipant(random);
        default -> {
          if (random.nextBoolean()) {
            toggleChannelMember(random);
          } else {
            toggleDevice(random);
          }
        }
      }
      drainAndVerify(when, ranLapse);
    }

    void verifyQuiescence() {
      var lapsed = stores.tasks().lapse();
      assertEquals(oracle.commitLapse(now()), lapsed, "quiescence lapse count");
      for (var dev : devices) {
        if (!dev.connected()) {
          dev.connect(stores);
        }
      }
      drainAndVerify("quiescence", true);
    }

    void close() {
      for (var dev : devices) {
        dev.disconnect(hub);
      }
      hub.close();
    }

    private void drainAndVerify(String when, boolean checkLapseInvariant) {
      for (var dev : devices) {
        if (dev.connected()) {
          dev.drain(when, stores, oracle);
          dev.verifyBoard(when, stores, channelId);
        }
      }
      verifyStoreInvariants(when, checkLapseInvariant);
    }

    private void verifyStoreInvariants(String when, boolean checkLapseInvariant) {
      var badRows =
          db.query(
              "SELECT thread_id FROM thread_tasks WHERE (claimant IS NULL) <> (stage <> 'in_progress')"
                  + " OR (claimant IS NULL) <> (claim_token IS NULL)"
                  + " OR (claimant IS NULL) <> (claim_client_id IS NULL)"
                  + " OR (claimant IS NULL) <> (claimed_at IS NULL)"
                  + " OR (claimant IS NULL AND claim_lapses_at IS NOT NULL)",
              row -> row.text(0));
      assertEquals(List.of(), badRows, when + ": single-claimant invariant");
      var waitingOnDropped =
          db.query(
              "SELECT w.thread_id FROM task_waits w"
                  + " JOIN thread_tasks k ON k.thread_id = w.thread_id"
                  + " JOIN thread_tasks d ON d.thread_id = w.waits_for"
                  + " WHERE k.stage NOT IN ('done', 'dropped') AND d.stage = 'dropped'",
              row -> row.text(0));
      assertEquals(
          List.of(), waitingOnDropped, when + ": no task that is not done waits for a dropped one");
      if (checkLapseInvariant) {
        var overdue =
            db.query(
                "SELECT thread_id FROM thread_tasks"
                    + " WHERE stage = 'in_progress' AND needs IS NULL AND claim_lapses_at <= ?",
                row -> row.text(0),
                now());
        assertEquals(List.of(), overdue, when + ": no overdue unblocked claim after lapse()");
      }
    }

    private void putOnBoardOrEdit(Random random) {
      var actor = pick(random, people);
      var tid = pick(random, oracle.threadIds());
      var stage = random.nextInt(3) == 0 ? pick(random, STAGES) : null;
      var change = new TaskStore.Change(stage, null, null, null, null, null);
      runPut(actor, tid, change, "put(" + stage + ")");
    }

    private void changeAccountable(Random random) {
      var actor = pick(random, people);
      var tid = pick(random, oracle.threadIds());
      var target = pick(random, people);
      var change = new TaskStore.Change(null, target, null, null, null, null);
      runPut(actor, tid, change, "accountable=" + pName(target));
    }

    private void changeNeeds(Random random) {
      var actor = pick(random, people);
      var tid = pick(random, oracle.threadIds());
      var target =
          random.nextInt(3) == 0 ? MessagingLimits.TASK_NEEDS_NOBODY : pick(random, people);
      var token = maybeToken(random, tid);
      var change = new TaskStore.Change(null, null, target, null, null, token);
      var named = MessagingLimits.TASK_NEEDS_NOBODY.equals(target) ? target : pName(target);
      runPut(actor, tid, change, "needs=" + named);
    }

    private void changeWaitsFor(Random random) {
      var tid = pick(random, oracle.threadIds());
      var actor = likelyActor(random, tid);
      var count = random.nextInt(3);
      var waits = new ArrayList<String>();
      for (var i = 0; i < count; i++) {
        waits.add(pick(random, oracle.threadIds()));
      }
      var change = new TaskStore.Change(null, null, null, waits, null, null);
      runPut(actor, tid, change, "waits=" + waits.size());
    }

    private void changeLimit(Random random) {
      var actor = pick(random, people);
      var tid = pick(random, oracle.threadIds());
      var limit = new Task.Limit(100L + random.nextInt(5_000), 60L + random.nextInt(3_600));
      var change = new TaskStore.Change(null, null, null, null, limit, null);
      runPut(actor, tid, change, "limit=" + limit.cents());
    }

    private void changeStage(Random random) {
      var waitingOnDropped = oracle.waitingOnDropped();
      if (!waitingOnDropped.isEmpty() && random.nextBoolean()) {
        var tid = pick(random, waitingOnDropped);
        runPut(
            oracle.taskOf(tid).accountable,
            tid,
            new TaskStore.Change(Task.Stage.READY, null, null, null, null, null),
            "reopen a task that waits for a dropped one");
        return;
      }
      var waitedFor = oracle.waitedFor();
      if (!waitedFor.isEmpty() && random.nextInt(3) == 0) {
        var tid = pick(random, waitedFor);
        if (random.nextBoolean()) {
          for (var waiter : oracle.waitersOf(tid)) {
            runPut(
                oracle.taskOf(waiter).accountable,
                waiter,
                new TaskStore.Change(Task.Stage.DONE, null, null, null, null, null),
                "close a waiter");
          }
        }
        runPut(
            oracle.taskOf(tid).accountable,
            tid,
            new TaskStore.Change(Task.Stage.DROPPED, null, null, null, null, null),
            "drop a task waited for");
        return;
      }
      var tid = pick(random, oracle.threadIds());
      var actor = likelyActor(random, tid);
      var stage = likelyStage(random, tid);
      var token = maybeToken(random, tid);
      var change = new TaskStore.Change(stage, null, null, null, null, token);
      runPut(actor, tid, change, "stage=" + stage.wire());
    }

    private void runPut(String actor, String tid, TaskStore.Change change, String tag) {
      ops.add(pName(actor) + " " + tag + " on t" + tIdx(tid));
      var pred = oracle.predictPut(actor, tid, change, now());
      if (pred.failure() != null) {
        var refusal =
            assertThrows(pred.failure(), () -> stores.tasks().put(actor, tid, change), tag);
        if ("Other tasks wait for this one.".equals(refusal.getMessage())) {
          walked("drop refused while waited for");
        }
        if ("This task waits for a dropped task: stop waiting for it first."
            .equals(refusal.getMessage())) {
          walked("reopen refused while waiting for a dropped task");
        }
        return;
      }
      var before = oracle.taskOf(tid) == null ? null : oracle.taskOf(tid).copy();
      if (oracle.lapsed(tid, now())) {
        walked("settle lapse");
        before.clearClaim(now());
      }
      var actual = stores.tasks().put(actor, tid, change);
      oracle.commitPut(actor, tid, change, now());
      walkedPut(before, actual.value().task());
      assertEquals(
          before == null || before.stage != actual.value().task().stage() ? now() : before.stageAt,
          actual.value().task().stageAt(),
          tag + " stage_at moves with the stage alone");
      assertEquals(pred.created(), actual.created(), tag + " created");
      assertEquals(pred.stage(), actual.value().task().stage(), tag + " stage");
      assertEquals(pred.claimant(), actual.value().task().claimant(), tag + " claimant");
    }

    private void walkedPut(TaskBoardOracle.ModelTask before, Task after) {
      if (before == null) {
        walked("put");
        return;
      }
      if (before.stage != after.stage()) {
        walked("move to " + after.stage().wire());
      }
      if (!before.accountable.equals(after.accountable())) {
        walked("set accountable");
      }
      if (!Objects.equals(before.needs, after.needs())) {
        walked("set needs");
      }
      if (!before.waitsFor.equals(after.waitsFor())) {
        walked("set waits_for");
      }
      if (!Objects.equals(before.limit, after.limit())) {
        walked("set limit");
      }
    }

    private void walkedSettle(String tid) {
      if (oracle.lapsed(tid, now())) {
        walked("settle lapse");
      }
    }

    private void walked(String path) {
      walked.merge(path, 1, Integer::sum);
    }

    private void claimTask(Random random, boolean takeOver) {
      var actor = pick(random, people);
      var tid = pick(random, oracle.threadIds());
      var clientId = "cl-" + (++seq);
      var claimer = pick(random, CLAIMERS);
      ops.add(
          pName(actor) + (takeOver ? " takeOver" : " claim") + " t" + tIdx(tid) + " as " + claimer);
      var pred = oracle.predictClaim(actor, tid, clientId, takeOver, now());
      if (pred.failure() != null) {
        assertThrows(
            pred.failure(), () -> stores.tasks().claim(actor, tid, clientId, takeOver, claimer));
        return;
      }
      walkedSettle(tid);
      var actual = stores.tasks().claim(actor, tid, clientId, takeOver, claimer);
      if (actual.created()) {
        assertEquals(
            claimer == TaskStore.Claimer.AGENT
                ? now().plus(MessagingLimits.TASK_CLAIM_LAPSE)
                : null,
            actual.lapsesAt(),
            "only an agent's claim has a bound");
      }
      oracle.commitClaim(
          actor, tid, clientId, actual.token(), actual.lapsesAt(), actual.created(), now());
      rememberToken(tid, actual.token());
      lastClaimClient.put(tid + "|" + actor, clientId);
      walked(!actual.created() ? "claim retry" : takeOver ? "take over" : "claim");
      assertEquals(pred.created(), actual.created());
      assertEquals(pred.stage(), actual.thread().task().stage());
      assertEquals(pred.claimant(), actual.thread().task().claimant());
    }

    private void retryClaim(Random random) {
      var actor = pick(random, people);
      var tid = pick(random, oracle.threadIds());
      var clientId = lastClaimClient.get(tid + "|" + actor);
      if (clientId == null) {
        claimTask(random, false);
        return;
      }
      ops.add(pName(actor) + " retryClaim " + clientId + " on t" + tIdx(tid));
      var claimer = pick(random, CLAIMERS);
      var pred = oracle.predictClaim(actor, tid, clientId, false, now());
      if (pred.failure() != null) {
        assertThrows(
            pred.failure(), () -> stores.tasks().claim(actor, tid, clientId, false, claimer));
        return;
      }
      var actual = stores.tasks().claim(actor, tid, clientId, false, claimer);
      oracle.commitClaim(
          actor, tid, clientId, actual.token(), actual.lapsesAt(), actual.created(), now());
      rememberToken(tid, actual.token());
      walked(actual.created() ? "claim" : "claim retry");
      assertEquals(pred.created(), actual.created());
      assertEquals(pred.stage(), actual.thread().task().stage());
      assertEquals(pred.claimant(), actual.thread().task().claimant());
    }

    private void renewClaim(Random random) {
      var tid = pick(random, oracle.threadIds());
      var actor = likelyActor(random, tid);
      var token = pickTokenOrFresh(random, tid);
      ops.add(pName(actor) + " renew t" + tIdx(tid));
      var pred = oracle.predictRenew(actor, tid, token, now());
      if (pred.failure() != null) {
        assertThrows(pred.failure(), () -> stores.tasks().renew(actor, tid, token));
        return;
      }
      var actual = stores.tasks().renew(actor, tid, token);
      oracle.commitRenew(tid, actual.lapsesAt());
      walked("renew");
      assertEquals(pred.stage(), actual.thread().task().stage());
      assertEquals(pred.claimant(), actual.thread().task().claimant());
    }

    private void releaseClaim(Random random) {
      var tid = pick(random, oracle.threadIds());
      var actor = likelyActor(random, tid);
      var token = pickTokenOrFresh(random, tid);
      ops.add(pName(actor) + " release t" + tIdx(tid));
      var pred = oracle.predictRelease(actor, tid, token, now());
      if (pred.failure() != null) {
        assertThrows(pred.failure(), () -> stores.tasks().release(actor, tid, token));
        return;
      }
      var actual = stores.tasks().release(actor, tid, token);
      oracle.commitRelease(tid, now());
      walked("release");
      assertEquals(pred.stage(), actual.value().task().stage());
      assertEquals(pred.claimant(), actual.value().task().claimant());
    }

    private void removeTask(Random random) {
      var actor = pick(random, people);
      var tid = pick(random, oracle.threadIds());
      ops.add(pName(actor) + " remove t" + tIdx(tid));
      var pred = oracle.predictRemove(actor, tid, now());
      if (pred.failure() != null) {
        assertThrows(pred.failure(), () -> stores.tasks().remove(actor, tid));
        return;
      }
      var onBoard = oracle.taskOf(tid) != null;
      walkedSettle(tid);
      var actual = stores.tasks().remove(actor, tid);
      oracle.commitRemove(tid);
      if (onBoard) {
        walked("remove");
      }
      assertEquals(null, actual.value().task());
    }

    private void advanceClock(Random random) {
      var hours = 1 + random.nextInt(30);
      clock.advance(Duration.ofHours(hours));
      ops.add("advance +" + hours + "h");
    }

    private void runLapse() {
      ops.add("lapse()");
      var expected = oracle.commitLapse(now());
      var actual = stores.tasks().lapse();
      assertEquals(expected, actual, "lapse count");
      if (actual > 0) {
        walked("lapse");
      }
    }

    private void postMessage(Random random) {
      var tid = pick(random, oracle.threadIds());
      var visible = people.stream().filter(p -> oracle.sees(p, tid)).toList();
      if (visible.isEmpty()) {
        return;
      }
      var actor = pick(random, visible);
      ops.add(pName(actor) + " post on t" + tIdx(tid));
      stores
          .messages()
          .postMessage(
              actor, tid, "m-" + (++seq), "hello " + seq, ThreadMessages.ReplyWhen.NOW, List.of());
    }

    private void toggleRestrictedParticipant(Random random) {
      var restricted = oracle.threadIds().stream().filter(oracle::isRestricted).toList();
      var tid = pick(random, restricted);
      var visible = people.stream().filter(p -> oracle.sees(p, tid)).toList();
      if (visible.isEmpty()) {
        return;
      }
      var actor = pick(random, visible);
      var current = oracle.participantsOf(tid);
      if (random.nextBoolean()) {
        var absent = oracle.activeMembers().stream().filter(m -> !current.contains(m)).toList();
        if (absent.isEmpty()) {
          return;
        }
        var target = pick(random, absent);
        ops.add(pName(actor) + " addParticipant " + pName(target) + " to t" + tIdx(tid));
        stores.threads().addParticipant(actor, tid, target);
        oracle.addParticipant(tid, target);
      } else {
        var removable = current.stream().filter(p -> !p.equals(oracle.ownerOf(tid))).toList();
        if (removable.isEmpty()) {
          return;
        }
        var target = pick(random, removable);
        ops.add(pName(actor) + " removeParticipant " + pName(target) + " from t" + tIdx(tid));
        stores.threads().removeParticipant(actor, tid, target);
        oracle.removeParticipant(tid, target);
      }
    }

    private void toggleChannelMember(Random random) {
      var active = oracle.activeMembers();
      var outside = people.stream().filter(p -> !active.contains(p)).toList();
      if (!outside.isEmpty() && (active.size() <= 1 || random.nextBoolean())) {
        var actor = pick(random, active);
        var target = pick(random, outside);
        ops.add(pName(actor) + " addMember " + pName(target));
        stores.channels().addMember(actor, channelId, target);
        oracle.addMember(target);
        return;
      }
      if (active.size() <= 1) {
        return;
      }
      var target = pick(random, active);
      ops.add(pName(target) + " leaveChannel");
      stores.channels().removeMember(target, channelId, target);
      oracle.removeMember(target);
    }

    private void toggleDevice(Random random) {
      var dev = pick(random, devices);
      if (dev.connected()) {
        ops.add("disconnect " + dev.label());
        dev.disconnect(hub);
      } else {
        ops.add("connect " + dev.label());
        dev.connect(stores);
      }
    }

    /** Half the time someone the rules let act on the task, so runs reach its later stages. */
    private String likelyActor(Random random, String tid) {
      var task = oracle.taskOf(tid);
      if (task == null || random.nextBoolean()) {
        return pick(random, people);
      }
      return task.claimant != null && random.nextBoolean() ? task.claimant : task.accountable;
    }

    /** Half the time a stage the task's own stage can move to. */
    private Task.Stage likelyStage(Random random, String tid) {
      var task = oracle.taskOf(tid);
      if (task == null || random.nextBoolean()) {
        return pick(random, STAGES);
      }
      return switch (task.stage) {
        case IN_PROGRESS ->
            pick(random, List.of(Task.Stage.IN_REVIEW, Task.Stage.DONE, Task.Stage.READY));
        case IN_REVIEW -> random.nextBoolean() ? Task.Stage.DONE : Task.Stage.READY;
        case DONE, DROPPED -> Task.Stage.READY;
        case READY -> random.nextBoolean() ? Task.Stage.DROPPED : Task.Stage.DONE;
      };
    }

    private String maybeToken(Random random, String tid) {
      var choice = random.nextInt(3);
      if (choice == 0) {
        return null;
      }
      if (choice == 1) {
        var task = oracle.taskOf(tid);
        return task != null && task.claimToken != null ? task.claimToken : null;
      }
      return pickTokenOrFresh(random, tid);
    }

    private String pickTokenOrFresh(Random random, String tid) {
      if (random.nextInt(4) == 0) {
        return null;
      }
      var task = oracle.taskOf(tid);
      if (task != null && task.claimToken != null && random.nextBoolean()) {
        return task.claimToken;
      }
      var history = seenTokens.get(tid);
      if (history != null && !history.isEmpty() && random.nextBoolean()) {
        return pick(random, history);
      }
      return Ids.newId().toString();
    }

    private void rememberToken(String tid, String token) {
      var list = seenTokens.computeIfAbsent(tid, ignored -> new ArrayList<>());
      if (!list.contains(token)) {
        list.add(token);
      }
    }

    private Instant now() {
      return clock.instant();
    }

    private String pName(String personId) {
      return "p" + people.indexOf(personId);
    }

    private int tIdx(String tid) {
      return oracle.threadIds().indexOf(tid);
    }

    private static <T> T pick(Random random, List<T> from) {
      return from.get(random.nextInt(from.size()));
    }
  }
}
