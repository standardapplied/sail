/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static ai.singlr.sail.store.TaskStore.Claimer.AGENT;
import static ai.singlr.sail.store.TaskStore.Claimer.PERSON;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Actor;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class TaskStoreTest {

  private static final Instant START = Instant.parse("2026-12-08T12:00:00.000Z");

  private Sqlite db;
  private FdeStore fdes;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages messages;
  private TaskStore tasks;
  private AtomicReference<Instant> clock;
  private List<StreamLog.Audience> told;
  private String ada;
  private String bob;
  private String carol;
  private String outsider;
  private String channelId;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    clock = new AtomicReference<>(START);
    fdes = new FdeStore(db);
    told = new ArrayList<>();
    log = new StreamLog(db, (event, audience) -> told.add(audience));
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    messages = new ThreadMessages(db, log);
    tasks = new TaskStore(db, log, clock::get);
    ada = fdes.add("ada", "Ada Lovelace", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    carol = fdes.add("carol", "Carol", "carol@example.com", "member").id();
    outsider = fdes.add("out", "Outsider", "out@example.com", "member").id();
    channelId = channels.createChannel(ada, "ch-1", "app").value().id();
    channels.addMember(ada, channelId, bob);
    channels.addMember(ada, channelId, carol);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void putOnBoardDefaultsStageAccountableNeedsWaitsLimitAndRefusesNonReadyOrToken() {
    var tid = openThread(ada, "t1");
    var activityBefore = threads.thread(ada, tid).value().activity();

    assertEquals(
        "A thread goes on the board as ready.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, tid, stageOnly(Task.Stage.DONE)))
            .getMessage());
    assertEquals(
        "The claim was lost.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    tasks.put(
                        ada,
                        tid,
                        new TaskStore.Change(
                            Task.Stage.READY, null, null, null, null, Ids.newId().toString())))
            .getMessage());

    var eventsBefore = ChannelStoreTest.eventCount(db);
    var placed = tasks.put(bob, tid, emptyChange());
    assertTrue(placed.created());
    var task = placed.value().task();
    assertEquals(Task.Stage.READY, task.stage());
    assertEquals(bob, task.accountable());
    assertNull(task.needs());
    assertNull(task.claimant());
    assertNull(task.claimedAt());
    assertEquals(List.of(), task.waitsFor());
    assertNull(task.limit());
    assertEquals(activityBefore, placed.value().activity(), "task write does not move activity");
    assertEquals(eventsBefore + 2, ChannelStoreTest.eventCount(db));
    var placedEvents = ChannelStoreTest.readEvents(db);
    assertEquals("task.changed", placedEvents.get(placedEvents.size() - 2).get("type"));
    assertEquals("counts.changed", placedEvents.getLast().get("type"));

    var noChange =
        tasks.put(
            carol,
            tid,
            new TaskStore.Change(
                Task.Stage.READY, bob, MessagingLimits.TASK_NEEDS_NOBODY, List.of(), null, null));
    assertFalse(noChange.created());
    assertEquals(eventsBefore + 2, ChannelStoreTest.eventCount(db), "no-op writes no event");

    var t2 = openThread(ada, "t2");
    var explicit =
        tasks.put(
            ada,
            t2,
            new TaskStore.Change(
                Task.Stage.READY, bob, carol, List.of(tid), new Task.Limit(2550L, 600L), null));
    assertTrue(explicit.created());
    assertEquals(bob, explicit.value().task().accountable());
    assertEquals(carol, explicit.value().task().needs());
    assertEquals(List.of(tid), explicit.value().task().waitsFor());
    assertEquals(new Task.Limit(2550L, 600L), explicit.value().task().limit());
  }

  @Test
  void everyAllowedAndRefusedStageMoveEnforcesExactRulesAndSentences() {
    var tid = openThread(ada, "t-moves");
    tasks.put(ada, tid, emptyChange());

    assertEquals(
        "A task is taken by claiming it.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, tid, stageOnly(Task.Stage.IN_PROGRESS)))
            .getMessage());
    assertEquals(
        "A task that is ready cannot be moved to in_review.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, tid, stageOnly(Task.Stage.IN_REVIEW)))
            .getMessage());
    assertEquals(
        "Only the accountable person moves this task to done.",
        assertThrows(
                MessagingRefusedException.class,
                () -> tasks.put(bob, tid, stageOnly(Task.Stage.DONE)))
            .getMessage());
    assertEquals(
        "Only the accountable person moves this task to dropped.",
        assertThrows(
                MessagingRefusedException.class,
                () -> tasks.put(bob, tid, stageOnly(Task.Stage.DROPPED)))
            .getMessage());

    var claim1 = tasks.claim(bob, tid, "c1", false, PERSON);
    assertEquals(
        "A claimed task goes back to ready by releasing it.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(bob, tid, stageOnly(Task.Stage.READY)))
            .getMessage());
    assertEquals(
        "Only the accountable person moves this task to ready.",
        assertThrows(
                MessagingRefusedException.class,
                () -> tasks.put(carol, tid, stageOnly(Task.Stage.READY)))
            .getMessage());
    assertEquals(
        "Bob holds this task.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(carol, tid, stageOnly(Task.Stage.IN_REVIEW)))
            .getMessage(),
        "whoever is neither its claimant nor accountable is told who holds it");
    assertEquals(
        "Bob holds this task.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(carol, tid, stageOnly(Task.Stage.DONE)))
            .getMessage());
    assertEquals(
        "Only the accountable person moves this task to dropped.",
        assertThrows(
                MessagingRefusedException.class,
                () ->
                    tasks.put(
                        bob,
                        tid,
                        new TaskStore.Change(
                            Task.Stage.DROPPED, null, null, null, null, claim1.token())))
            .getMessage());

    var inReview =
        tasks.put(
            bob,
            tid,
            new TaskStore.Change(Task.Stage.IN_REVIEW, null, null, null, null, claim1.token()));
    assertEquals(Task.Stage.IN_REVIEW, inReview.value().task().stage());
    assertNull(inReview.value().task().claimant(), "leaving in_progress ends the claim");
    assertNull(inReview.value().task().claimedAt());
    assertEquals(
        "The claim was lost.",
        assertThrows(MessagingConflictException.class, () -> tasks.renew(bob, tid, claim1.token()))
            .getMessage());

    assertEquals(
        "A task is taken by claiming it.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, tid, stageOnly(Task.Stage.IN_PROGRESS)))
            .getMessage());
    assertEquals(
        "Only the accountable person moves this task to ready.",
        assertThrows(
                MessagingRefusedException.class,
                () -> tasks.put(bob, tid, stageOnly(Task.Stage.READY)))
            .getMessage());
    assertEquals(
        "Only the accountable person moves this task to done.",
        assertThrows(
                MessagingRefusedException.class,
                () -> tasks.put(bob, tid, stageOnly(Task.Stage.DONE)))
            .getMessage());

    tasks.put(ada, tid, stageOnly(Task.Stage.READY));
    var claim2 = tasks.claim(bob, tid, "c2", false, PERSON);
    tasks.put(ada, tid, new TaskStore.Change(null, null, carol, null, null, null));
    var doneFromProgress = tasks.put(ada, tid, stageOnly(Task.Stage.DONE));
    assertEquals(Task.Stage.DONE, doneFromProgress.value().task().stage());
    assertNull(doneFromProgress.value().task().claimant());
    assertNull(doneFromProgress.value().task().needs(), "moving to done clears needs");
    assertEquals(
        "The claim was lost.",
        assertThrows(
                MessagingConflictException.class, () -> tasks.release(bob, tid, claim2.token()))
            .getMessage());

    assertEquals(
        "A task is taken by claiming it.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, tid, stageOnly(Task.Stage.IN_PROGRESS)))
            .getMessage());
    assertEquals(
        "A task that is done cannot be moved to in_review.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, tid, stageOnly(Task.Stage.IN_REVIEW)))
            .getMessage());
    assertEquals(
        "Only the accountable person moves this task to ready.",
        assertThrows(
                MessagingRefusedException.class,
                () -> tasks.put(bob, tid, stageOnly(Task.Stage.READY)))
            .getMessage());

    tasks.put(ada, tid, stageOnly(Task.Stage.READY));
    var claim3 = tasks.claim(bob, tid, "c3", false, PERSON);
    tasks.put(
        bob, tid, new TaskStore.Change(Task.Stage.DONE, null, null, null, null, claim3.token()));
    tasks.put(ada, tid, stageOnly(Task.Stage.DROPPED));
    assertEquals(
        "A task is taken by claiming it.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, tid, stageOnly(Task.Stage.IN_PROGRESS)))
            .getMessage());
    assertEquals(
        "A task that is dropped cannot be moved to in_review.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, tid, stageOnly(Task.Stage.IN_REVIEW)))
            .getMessage());
    assertEquals(
        "A task that is dropped cannot be moved to done.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, tid, stageOnly(Task.Stage.DONE)))
            .getMessage());
    assertEquals(
        "Only the accountable person moves this task to ready.",
        assertThrows(
                MessagingRefusedException.class,
                () -> tasks.put(bob, tid, stageOnly(Task.Stage.READY)))
            .getMessage());

    tasks.put(ada, tid, stageOnly(Task.Stage.READY));
    tasks.put(ada, tid, new TaskStore.Change(null, null, carol, null, null, null));
    var dropped = tasks.put(ada, tid, stageOnly(Task.Stage.DROPPED));
    assertNull(dropped.value().task().needs(), "moving to dropped clears needs");
    tasks.put(ada, tid, stageOnly(Task.Stage.READY));
    var claim4 = tasks.claim(bob, tid, "c4", false, PERSON);
    tasks.put(
        bob,
        tid,
        new TaskStore.Change(Task.Stage.IN_REVIEW, null, null, null, null, claim4.token()));
    var doneFromReview = tasks.put(ada, tid, stageOnly(Task.Stage.DONE));
    assertEquals(Task.Stage.DONE, doneFromReview.value().task().stage());
  }

  @Test
  void authorityForAccountableWaitsLimitNeedsAndDepartedAccountable() {
    var tid = openThread(ada, "t-auth");
    var dep = openThread(ada, "t-dep");
    tasks.put(ada, dep, emptyChange());
    tasks.put(ada, tid, emptyChange());

    assertEquals(
        "Only the accountable person hands the task to someone else.",
        assertThrows(
                MessagingRefusedException.class,
                () -> tasks.put(bob, tid, new TaskStore.Change(null, bob, null, null, null, null)))
            .getMessage());
    assertEquals(
        "Only the accountable person changes what the task waits for.",
        assertThrows(
                MessagingRefusedException.class,
                () ->
                    tasks.put(
                        bob, tid, new TaskStore.Change(null, null, null, List.of(dep), null, null)))
            .getMessage());
    assertEquals(
        "Only the accountable person changes the task's limit.",
        assertThrows(
                MessagingRefusedException.class,
                () ->
                    tasks.put(
                        bob,
                        tid,
                        new TaskStore.Change(
                            null, null, null, null, new Task.Limit(500L, 60L), null)))
            .getMessage());
    assertEquals(
        "Only the claimant or the accountable person says who the task waits on.",
        assertThrows(
                MessagingRefusedException.class,
                () ->
                    tasks.put(bob, tid, new TaskStore.Change(null, null, carol, null, null, null)))
            .getMessage());

    assertEquals(
        "Person '" + outsider + "' cannot see this thread.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    tasks.put(
                        ada, tid, new TaskStore.Change(null, outsider, null, null, null, null)))
            .getMessage());
    assertEquals(
        "Person '" + outsider + "' cannot see this thread.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    tasks.put(
                        ada, tid, new TaskStore.Change(null, null, outsider, null, null, null)))
            .getMessage());

    tasks.put(
        ada,
        tid,
        new TaskStore.Change(null, null, null, List.of(dep), new Task.Limit(1000L, 300L), null));
    tasks.put(ada, tid, new TaskStore.Change(null, bob, null, null, null, null));
    assertEquals(bob, threads.thread(ada, tid).value().task().accountable());

    channels.removeMember(ada, channelId, bob);
    var taken = tasks.put(carol, tid, new TaskStore.Change(null, carol, null, null, null, null));
    assertEquals(
        carol,
        taken.value().task().accountable(),
        "anyone who can post replaces departed accountable");
    channels.addMember(ada, channelId, bob);

    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", carol);
    var afterDisabled =
        tasks.put(bob, tid, new TaskStore.Change(null, bob, null, null, null, null));
    assertEquals(
        bob, afterDisabled.value().task().accountable(), "disabled accountable may be replaced");
    db.execute("UPDATE fdes SET status = 'active' WHERE id = ?", carol);
  }

  @Test
  void claimRetryConflictBlockingTakeOverRenewReleaseAndTokenRules() {
    var dep = openThread(ada, "t-dep");
    var tid = openThread(ada, "t-claim");

    assertEquals(
        "This thread is not on the board.",
        assertThrows(
                MessagingConflictException.class, () -> tasks.claim(ada, tid, "c0", false, PERSON))
            .getMessage());
    assertEquals(
        "The claim was lost.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.renew(ada, tid, Ids.newId().toString()))
            .getMessage());
    assertEquals(
        "The claim was lost.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.release(ada, tid, Ids.newId().toString()))
            .getMessage());

    tasks.put(ada, dep, emptyChange());
    tasks.put(ada, tid, new TaskStore.Change(null, null, null, List.of(dep), null, null));

    assertEquals(
        "This task waits for others that are not done.",
        assertThrows(
                MessagingConflictException.class, () -> tasks.claim(bob, tid, "c1", false, PERSON))
            .getMessage());

    var depClaim = tasks.claim(ada, dep, "cd1", false, PERSON);
    tasks.put(
        ada, dep, new TaskStore.Change(Task.Stage.DONE, null, null, null, null, depClaim.token()));

    assertEquals(
        "Nobody holds this task: claim it.",
        assertThrows(
                MessagingConflictException.class, () -> tasks.claim(ada, tid, "to0", true, PERSON))
            .getMessage());
    assertEquals(
        "Only the accountable person takes a task over.",
        assertThrows(
                MessagingRefusedException.class, () -> tasks.claim(bob, tid, "to1", true, PERSON))
            .getMessage());

    clock.set(START.plusNanos(987_654L));
    var claimed = tasks.claim(bob, tid, "c-bob", false, PERSON);
    assertTrue(claimed.created());
    assertEquals(START, claimed.thread().task().claimedAt(), "clock truncated to millis");
    assertNull(claimed.lapsesAt(), "a person's claim has no bound");

    var eventsAfterClaim = ChannelStoreTest.eventCount(db);
    var retried = tasks.claim(bob, tid, "c-bob", false, PERSON);
    assertFalse(retried.created());
    assertEquals(claimed.token(), retried.token());
    assertEquals(claimed.lapsesAt(), retried.lapsesAt());
    assertEquals(eventsAfterClaim, ChannelStoreTest.eventCount(db), "retry writes nothing");

    assertEquals(
        "Bob holds this task.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.claim(carol, tid, "c-carol", false, PERSON))
            .getMessage());
    assertEquals(
        "The claim was lost.",
        assertThrows(
                MessagingConflictException.class, () -> tasks.renew(carol, tid, claimed.token()))
            .getMessage(),
        "another person cannot use the live token");
    assertEquals(
        "The claim was lost.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.renew(bob, tid, Ids.newId().toString()))
            .getMessage());
    assertEquals(
        "The claim was lost.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    tasks.put(
                        ada,
                        tid,
                        new TaskStore.Change(
                            null, null, carol, null, null, Ids.newId().toString())))
            .getMessage(),
        "wrong claim_token refused even for accountable");

    clock.set(START.plus(Duration.ofHours(2)));
    var renewed = tasks.renew(bob, tid, claimed.token());
    assertFalse(renewed.created());
    assertEquals(claimed.token(), renewed.token());
    assertNull(renewed.lapsesAt(), "renewing a person's claim gives it no bound");
    assertEquals(eventsAfterClaim, ChannelStoreTest.eventCount(db), "renew appends no event");

    assertEquals(
        "Only the accountable person takes a task over.",
        assertThrows(
                MessagingRefusedException.class,
                () -> tasks.claim(carol, tid, "to-carol", true, PERSON))
            .getMessage());
    var takenOver = tasks.claim(ada, tid, "to-ada-1", true, PERSON);
    assertTrue(takenOver.created());
    assertNotEquals(claimed.token(), takenOver.token());
    assertEquals(ada, takenOver.thread().task().claimant());
    assertEquals(
        "The claim was lost.",
        assertThrows(MessagingConflictException.class, () -> tasks.renew(bob, tid, claimed.token()))
            .getMessage(),
        "old token dies on take-over");

    var selfTakeOver = tasks.claim(ada, tid, "to-ada-2", true, PERSON);
    assertTrue(selfTakeOver.created());
    assertNotEquals(takenOver.token(), selfTakeOver.token());
    assertEquals(
        "The claim was lost.",
        assertThrows(
                MessagingConflictException.class, () -> tasks.renew(ada, tid, takenOver.token()))
            .getMessage());

    tasks.put(ada, tid, new TaskStore.Change(null, null, carol, null, null, selfTakeOver.token()));
    var released = tasks.release(ada, tid, selfTakeOver.token());
    assertEquals(Task.Stage.READY, released.value().task().stage());
    assertNull(released.value().task().claimant());
    assertEquals(carol, released.value().task().needs(), "release keeps needs");
    assertEquals(
        "The claim was lost.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.release(ada, tid, selfTakeOver.token()))
            .getMessage());

    tasks.put(ada, tid, stageOnly(Task.Stage.DROPPED));
    assertEquals(
        "A task that is dropped cannot be claimed.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.claim(bob, tid, "c-drop", false, PERSON))
            .getMessage());
    assertNoTokenInStreamEvents(
        List.of(claimed.token(), takenOver.token(), selfTakeOver.token(), depClaim.token()));
  }

  @Test
  void waitsForValidatesCyclesCapDuplicatesChannelVisibilityAndRestrictedRules() {
    var a = openThread(ada, "t-a");
    var b = openThread(ada, "t-b");
    var c = openThread(ada, "t-c");
    var notATask = openThread(ada, "t-plain");
    var secret = restrictedThread(ada, "t-secret");
    var otherChannel = channels.createChannel(ada, "ch-2", "ops").value().id();
    var otherTask =
        threads
            .createThread(
                ada,
                otherChannel,
                "t-other",
                "Other",
                "hi",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    tasks.put(ada, a, emptyChange());
    tasks.put(ada, b, emptyChange());
    tasks.put(ada, c, emptyChange());
    tasks.put(ada, otherTask, emptyChange());
    tasks.put(ada, secret, emptyChange());

    assertEquals(
        "A task cannot wait for itself.",
        assertThrows(IllegalArgumentException.class, () -> tasks.put(ada, a, waitsOnly(List.of(a))))
            .getMessage());
    assertEquals(
        "Duplicate thread id '" + b + "' in waits_for.",
        assertThrows(
                IllegalArgumentException.class, () -> tasks.put(ada, a, waitsOnly(List.of(b, b))))
            .getMessage());

    var tooMany = new ArrayList<String>();
    for (var i = 0; i <= MessagingLimits.TASK_WAITS_MAX; i++) {
      tooMany.add(Ids.newId().toString());
    }
    assertEquals(
        "A task can wait for at most " + MessagingLimits.TASK_WAITS_MAX + " others.",
        assertThrows(IllegalArgumentException.class, () -> tasks.put(ada, a, waitsOnly(tooMany)))
            .getMessage());

    var unknownId = Ids.newId().toString();
    for (var bad : List.of(unknownId, otherTask, notATask, secret)) {
      assertEquals(
          "Thread '" + bad + "' is not a task on this channel's board.",
          assertThrows(
                  IllegalArgumentException.class, () -> tasks.put(ada, a, waitsOnly(List.of(bad))))
              .getMessage());
    }

    assertEquals(
        "A restricted thread's task waits for nothing.",
        assertThrows(
                IllegalArgumentException.class, () -> tasks.put(ada, secret, waitsOnly(List.of(a))))
            .getMessage());

    tasks.put(ada, a, waitsOnly(List.of(b)));
    assertEquals(
        "That would make the tasks wait for each other.",
        assertThrows(
                MessagingConflictException.class, () -> tasks.put(ada, b, waitsOnly(List.of(a))))
            .getMessage(),
        "2-cycle refused");

    tasks.put(ada, b, waitsOnly(List.of(c)));
    assertEquals(
        "That would make the tasks wait for each other.",
        assertThrows(
                MessagingConflictException.class, () -> tasks.put(ada, c, waitsOnly(List.of(a))))
            .getMessage(),
        "3-cycle refused");

    var d = openThread(ada, "t-d");
    tasks.put(ada, d, emptyChange());
    tasks.put(ada, a, waitsOnly(List.of(b, c)));
    tasks.put(ada, c, waitsOnly(List.of(d)));
    tasks.put(ada, b, waitsOnly(List.of(d)));
    assertEquals(
        List.of(b, c).stream().sorted().toList(), threads.thread(ada, a).value().task().waitsFor());
  }

  @Test
  void needsSuspendsLapseClearingRestartsBoundAndExactBoundaryLapsesThroughSettleAndPass() {
    var t1 = openThread(ada, "t-lapse-settle");
    var t2 = openThread(ada, "t-lapse-pass");
    var t3 = openThread(ada, "t-lapse-needs");
    tasks.put(ada, t1, emptyChange());
    tasks.put(ada, t2, emptyChange());
    tasks.put(ada, t3, emptyChange());

    var c1 = tasks.claim(bob, t1, "c1", false, AGENT);
    var c2 = tasks.claim(bob, t2, "c2", false, AGENT);
    var c3 = tasks.claim(bob, t3, "c3", false, AGENT);
    tasks.put(bob, t3, new TaskStore.Change(null, null, ada, null, null, c3.token()));

    var bound = START.plus(MessagingLimits.TASK_CLAIM_LAPSE);
    clock.set(bound.minusMillis(1));
    assertEquals(0, tasks.lapse(), "1 ms before bound: nothing lapses");
    assertEquals(Task.Stage.IN_PROGRESS, threads.thread(ada, t1).value().task().stage());

    clock.set(bound);
    assertEquals(
        "The claim was lost.",
        assertThrows(MessagingConflictException.class, () -> tasks.renew(bob, t1, c1.token()))
            .getMessage(),
        "renew at exact bound refused via settleLapse");
    assertEquals(
        "The claim was lost.",
        assertThrows(MessagingConflictException.class, () -> tasks.release(bob, t1, c1.token()))
            .getMessage(),
        "release at exact bound refused via settleLapse");

    var eventsBeforeSettleClaim = ChannelStoreTest.readEvents(db).size();
    var reClaimed = tasks.claim(carol, t1, "c-carol", false, AGENT);
    assertTrue(reClaimed.created());
    assertEquals(carol, reClaimed.thread().task().claimant());
    var settledEvents = ChannelStoreTest.readEvents(db);
    var tail = settledEvents.subList(eventsBeforeSettleClaim, settledEvents.size());
    assertEquals(
        List.of(
            "message.added",
            "task.changed",
            "counts.changed",
            "counts.changed",
            "task.changed",
            "counts.changed"),
        tail.stream().map(e -> e.get("type")).toList());
    var noteObj = eventObject(tail.getFirst());
    assertEquals("note", noteObj.get("kind"));
    assertEquals(Actor.SYSTEM_HANDLE, noteObj.get("author"), "Sail says it, not the claimant");
    assertEquals("The claim on this task lapsed: it is ready again.", noteObj.get("text"));

    var eventsBeforePass = ChannelStoreTest.readEvents(db).size();
    assertEquals(1, tasks.lapse(), "t2 lapses; t3 has needs set so it stays claimed");
    assertEquals(Task.Stage.READY, threads.thread(ada, t2).value().task().stage());
    assertEquals(Task.Stage.IN_PROGRESS, threads.thread(ada, t3).value().task().stage());
    var passTail =
        ChannelStoreTest.readEvents(db)
            .subList(eventsBeforePass, ChannelStoreTest.readEvents(db).size());
    assertEquals(
        List.of("message.added", "task.changed", "counts.changed", "counts.changed"),
        passTail.stream().map(e -> e.get("type")).toList());
    var t2Msgs = messages.messages(ada, t2, null, 10).value().messages();
    assertEquals(ThreadMessages.MessageKind.NOTE, t2Msgs.getFirst().kind());
    assertEquals(Actor.SYSTEM_HANDLE, t2Msgs.getFirst().authorId());
    assertEquals("The claim on this task lapsed: it is ready again.", t2Msgs.getFirst().text());

    tasks.release(carol, t1, reClaimed.token());
    clock.set(bound.plus(Duration.ofHours(10)));
    assertEquals(0, tasks.lapse(), "claim with needs set never lapses");
    tasks.put(
        bob,
        t3,
        new TaskStore.Change(
            null, null, MessagingLimits.TASK_NEEDS_NOBODY, null, null, c3.token()));
    var restartedBound = clock.get().plus(MessagingLimits.TASK_CLAIM_LAPSE);
    clock.set(restartedBound.minusMillis(1));
    assertEquals(0, tasks.lapse(), "clearing needs restarted the 24h bound");
    clock.set(restartedBound);
    assertEquals(1, tasks.lapse(), "lapses at the restarted bound");
    assertEquals(Task.Stage.READY, threads.thread(ada, t3).value().task().stage());

    tasks.put(ada, t3, stageOnly(Task.Stage.DROPPED));
    assertEquals(
        "A task that is dropped waits on nobody.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, t3, new TaskStore.Change(null, null, bob, null, null, null)))
            .getMessage());
    assertNoTokenInStreamEvents(List.of(c1.token(), c2.token(), c3.token(), reClaimed.token()));
  }

  @Test
  void lapseHonorsBatchBound() {
    var total = MessagingLimits.TASK_LAPSE_BATCH + 5;
    for (var i = 0; i < total; i++) {
      var tid = openThread(ada, "tb-" + i);
      tasks.put(ada, tid, emptyChange());
      tasks.claim(ada, tid, "cb-" + i, false, AGENT);
    }
    clock.set(START.plus(MessagingLimits.TASK_CLAIM_LAPSE));

    assertEquals(MessagingLimits.TASK_LAPSE_BATCH, tasks.lapse());
    assertEquals(5, tasks.lapse());
    assertEquals(0, tasks.lapse());
  }

  @Test
  void removeRulesIdempotencyWaitersAndDepartedAccountable() {
    var dep = openThread(ada, "t-rem-dep");
    var waiter = openThread(ada, "t-rem-wait");
    var eventsBefore = ChannelStoreTest.eventCount(db);
    var idempotentNoTask = tasks.remove(ada, dep);
    assertNull(idempotentNoTask.value().task());
    assertEquals(
        eventsBefore, ChannelStoreTest.eventCount(db), "removing absent task writes nothing");

    tasks.put(ada, dep, emptyChange());
    tasks.put(ada, waiter, waitsOnly(List.of(dep)));

    assertEquals(
        "Only the accountable person takes the task off the board.",
        assertThrows(MessagingRefusedException.class, () -> tasks.remove(bob, dep)).getMessage());
    assertEquals(
        "Other tasks wait for this one.",
        assertThrows(MessagingConflictException.class, () -> tasks.remove(ada, dep)).getMessage());

    var claim = tasks.claim(bob, dep, "c-dep", false, PERSON);
    tasks.put(ada, waiter, waitsOnly(List.of()));
    var removed = tasks.remove(ada, dep);
    assertNull(removed.value().task());
    var removedEvent =
        ChannelStoreTest.readEvents(db).stream()
            .filter(e -> "task.removed".equals(e.get("type")))
            .reduce((first, second) -> second)
            .orElseThrow();
    var removedObj = eventObject(removedEvent);
    assertEquals(Task.Stage.IN_PROGRESS.wire(), removedObj.get("stage"));
    assertEquals(bob, removedObj.get("claimant"));
    assertEquals(
        "The claim was lost.",
        assertThrows(MessagingConflictException.class, () -> tasks.renew(bob, dep, claim.token()))
            .getMessage());

    tasks.put(ada, dep, new TaskStore.Change(null, bob, null, null, null, null));
    channels.removeMember(ada, channelId, bob);
    var removedByOther = tasks.remove(carol, dep);
    assertNull(removedByOther.value().task(), "anyone who can post removes when accountable left");
    assertNoTokenInStreamEvents(List.of(claim.token()));
  }

  @Test
  void restrictedVisibilityBoardPaginationBlockedByAndThreadStoreIntegration() {
    var t1 = openThread(ada, "t-b1");
    clock.set(START.plusMillis(10));
    var t2 = openThread(ada, "t-b2");
    clock.set(START.plusMillis(20));
    var secret = restrictedThread(ada, "t-b-secret");
    threads.addParticipant(ada, secret, bob);

    tasks.put(ada, t1, emptyChange());
    tasks.put(ada, t2, waitsOnly(List.of(t1)));
    tasks.put(ada, secret, emptyChange());

    for (var denied : List.of(carol, outsider)) {
      assertEquals(
          "Thread not found.",
          assertThrows(
                  MessagingNotFoundException.class, () -> tasks.put(denied, secret, emptyChange()))
              .getMessage());
      assertEquals(
          "Thread not found.",
          assertThrows(MessagingNotFoundException.class, () -> tasks.remove(denied, secret))
              .getMessage());
      assertEquals(
          "Thread not found.",
          assertThrows(
                  MessagingNotFoundException.class,
                  () -> tasks.claim(denied, secret, "x", false, PERSON))
              .getMessage());
      assertEquals(
          "Thread not found.",
          assertThrows(
                  MessagingNotFoundException.class,
                  () -> tasks.renew(denied, secret, Ids.newId().toString()))
              .getMessage());
      assertEquals(
          "Thread not found.",
          assertThrows(
                  MessagingNotFoundException.class,
                  () -> tasks.release(denied, secret, Ids.newId().toString()))
              .getMessage());
    }
    assertEquals(
        "Channel not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> new TaskBoard(db, log).page(outsider, channelId, null, 50))
            .getMessage());

    var carolEvents = log.page(carol, 0L, log.position());
    assertTrue(
        carolEvents.stream().noneMatch(e -> secret.equals(e.threadId())),
        "non-participant receives no stream event for restricted task");
    var bobEvents = log.page(bob, 0L, log.position());
    assertTrue(
        bobEvents.stream()
            .anyMatch(
                e -> secret.equals(e.threadId()) && e.type() == StreamLog.EventType.TASK_CHANGED));

    var carolBoard = new TaskBoard(db, log).page(carol, channelId, null, 50).value();
    assertEquals(
        List.of(t2, t1),
        carolBoard.cards().stream().map(c -> c.thread().id()).toList(),
        "restricted task absent from non-participant board, newest thread id first");
    assertEquals(List.of(t1), carolBoard.cards().getFirst().blockedBy());
    assertEquals(List.of(), carolBoard.cards().get(1).blockedBy());

    var page1 = new TaskBoard(db, log).page(bob, channelId, null, 2).value();
    assertEquals(2, page1.cards().size());
    assertTrue(page1.nextToken().isPresent());
    var page2 = new TaskBoard(db, log).page(bob, channelId, page1.nextToken().get(), 2).value();
    assertEquals(1, page2.cards().size());
    assertTrue(page2.nextToken().isEmpty());
    var allBobIds = new ArrayList<String>();
    page1.cards().forEach(c -> allBobIds.add(c.thread().id()));
    page2.cards().forEach(c -> allBobIds.add(c.thread().id()));
    assertEquals(List.of(secret, t2, t1), allBobIds);

    var c1 = tasks.claim(ada, t1, "c-done", false, PERSON);
    tasks.put(ada, t1, new TaskStore.Change(Task.Stage.DONE, null, null, null, null, c1.token()));
    var afterDone = new TaskBoard(db, log).page(carol, channelId, null, 50).value();
    assertEquals(
        List.of(), afterDone.cards().getFirst().blockedBy(), "blocked_by clears once done");

    assertEquals(Task.Stage.DONE, threads.thread(ada, t1).value().task().stage());
    assertTrue(
        threads.threads(ada, channelId, null, 50).value().threads().stream()
            .anyMatch(
                t -> t.id().equals(t1) && t.task() != null && t.task().stage() == Task.Stage.DONE));
    threads.addParticipant(ada, t1, bob);
    var changedEvent = ChannelStoreTest.readEvents(db).getLast();
    assertEquals("thread.changed", changedEvent.get("type"));
    var changedThread = eventObject(changedEvent);
    assertTrue(
        changedThread.containsKey("task"), "thread.changed carries task written by other stores");
  }

  @Test
  void aMalformedPersonOrTokenInAChangeIsRefusedBeforeAnythingIsRead() {
    var tid = openThread(ada, "t-shape");
    var notAPerson = "not a person";

    assertEquals(
        malformed("Accountable"),
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    tasks.put(
                        ada, tid, new TaskStore.Change(null, notAPerson, null, null, null, null)))
            .getMessage());
    assertEquals(
        malformed("Needs"),
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    tasks.put(
                        ada, tid, new TaskStore.Change(null, null, notAPerson, null, null, null)))
            .getMessage());
    assertEquals(
        "Claim token must be a canonical UUID.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    tasks.put(
                        ada,
                        tid,
                        new TaskStore.Change(null, null, null, null, null, "not-a-token")))
            .getMessage());
    assertNull(threads.thread(ada, tid).value().task());
  }

  @Test
  void aThreadGoesOnTheBoardOnlyWithPeopleAndTasksThatHold() {
    var tid = openThread(ada, "t-create-rules");
    var other = openThread(ada, "t-not-a-task");

    assertEquals(
        "Person '" + outsider + "' cannot see this thread.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    tasks.put(
                        ada, tid, new TaskStore.Change(null, outsider, null, null, null, null)))
            .getMessage());
    assertEquals(
        "Person '" + outsider + "' cannot see this thread.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    tasks.put(
                        ada, tid, new TaskStore.Change(null, null, outsider, null, null, null)))
            .getMessage());
    assertEquals(
        "Thread '" + other + "' is not a task on this channel's board.",
        assertThrows(
                IllegalArgumentException.class,
                () -> tasks.put(ada, tid, waitsOnly(List.of(other))))
            .getMessage());
    assertNull(threads.thread(ada, tid).value().task());

    var placed =
        tasks.put(
            ada,
            tid,
            new TaskStore.Change(null, null, MessagingLimits.TASK_NEEDS_NOBODY, null, null, null));
    assertNull(placed.value().task().needs());
  }

  @Test
  void aRestrictedThreadTakesOnlyItsParticipantsAsAccountableOrNeeded() {
    var secret = restrictedThread(ada, "t-secret-people");

    assertEquals(
        "Person '" + bob + "' cannot see this thread.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    tasks.put(ada, secret, new TaskStore.Change(null, bob, null, null, null, null)))
            .getMessage());
    threads.addParticipant(ada, secret, bob);
    tasks.put(ada, secret, new TaskStore.Change(null, bob, null, null, null, null));
    assertEquals(
        "Only the accountable person hands the task to someone else.",
        assertThrows(
                MessagingRefusedException.class,
                () ->
                    tasks.put(ada, secret, new TaskStore.Change(null, ada, null, null, null, null)))
            .getMessage());

    threads.removeParticipant(ada, secret, bob);

    var taken = tasks.put(ada, secret, new TaskStore.Change(null, ada, null, null, null, null));
    assertEquals(ada, taken.value().task().accountable());
  }

  @Test
  void aRestrictedThreadsTaskIsToldToItsParticipantsAlone() {
    var secret = restrictedThread(ada, "t-secret-told");
    told.clear();

    tasks.put(ada, secret, emptyChange());
    var claimed = tasks.claim(ada, secret, "c-secret", false, PERSON);
    tasks.release(ada, secret, claimed.token());
    tasks.remove(ada, secret);

    assertEquals(6, told.size());
    var sharedAudiences = told.stream().filter(a -> a.personId() == null).toList();
    assertEquals(4, sharedAudiences.size());
    sharedAudiences.forEach(audience -> assertEquals(List.of(ada), audience.participants()));
    var personalAudiences = told.stream().filter(a -> a.personId() != null).toList();
    assertEquals(2, personalAudiences.size());
    personalAudiences.forEach(audience -> assertEquals(ada, audience.personId()));
  }

  @Test
  void aLapseInARestrictedThreadNobodyTakesPartInAnyMoreIsToldToNobody() {
    var secret = restrictedThread(bob, "t-secret-emptied");
    tasks.put(bob, secret, emptyChange());
    tasks.claim(bob, secret, "c-emptied", false, AGENT);
    channels.removeMember(bob, channelId, bob);
    told.clear();
    clock.set(START.plus(MessagingLimits.TASK_CLAIM_LAPSE));

    assertEquals(1, tasks.lapse());

    assertEquals(2, told.size());
    told.forEach(audience -> assertEquals(List.of(), audience.participants()));
  }

  @Test
  void aWriteThatSettlesALapseAnswersTheThreadWithTheNoteAsItsLast() {
    var changed = openThread(ada, "t-settle-put");
    var removed = openThread(ada, "t-settle-remove");
    var claimedAgain = openThread(ada, "t-settle-claim");
    for (var tid : List.of(changed, removed, claimedAgain)) {
      tasks.put(ada, tid, emptyChange());
      tasks.claim(bob, tid, "c-" + tid, false, AGENT);
    }
    clock.set(START.plus(MessagingLimits.TASK_CLAIM_LAPSE));

    var afterPut =
        tasks.put(ada, changed, new TaskStore.Change(null, carol, null, null, null, null));
    var afterRemove = tasks.remove(ada, removed);
    var afterClaim = tasks.claim(carol, claimedAgain, "c-again", false, AGENT);

    assertEquals(TaskLapse.LAPSE_NOTE, afterPut.value().last().text());
    assertEquals(Task.Stage.READY, afterPut.value().task().stage());
    assertEquals(TaskLapse.LAPSE_NOTE, afterRemove.value().last().text());
    assertNull(afterRemove.value().task());
    assertEquals(TaskLapse.LAPSE_NOTE, afterClaim.thread().last().text());
    assertEquals(carol, afterClaim.thread().task().claimant());
    assertEquals(
        threads.thread(ada, claimedAgain).value().activity(), afterClaim.thread().activity());
  }

  @Test
  void aChangeKeepsWhatItDoesNotName() {
    var dep = openThread(ada, "t-keep-dep");
    var tid = openThread(ada, "t-keep");
    tasks.put(ada, dep, emptyChange());
    var limit = new Task.Limit(1250L, 900L);
    tasks.put(ada, tid, new TaskStore.Change(null, null, bob, List.of(dep), limit, null));

    var handed = tasks.put(ada, tid, new TaskStore.Change(null, carol, null, null, null, null));

    assertEquals(bob, handed.value().task().needs());
    assertEquals(List.of(dep), handed.value().task().waitsFor());
    assertEquals(limit, handed.value().task().limit());
    var read = threads.thread(ada, tid).value().task();
    assertEquals(limit, read.limit());
    assertEquals(List.of(dep), read.waitsFor());
    assertEquals(bob, read.needs());
  }

  @Test
  void theSameLimitFromAnyoneIsNoChangeAndAnotherIsTheAccountablePersons() {
    var tid = openThread(ada, "t-limit");
    var limit = new Task.Limit(500L, 60L);
    tasks.put(ada, tid, new TaskStore.Change(null, null, null, null, limit, null));
    var events = ChannelStoreTest.eventCount(db);

    var same = tasks.put(bob, tid, new TaskStore.Change(null, null, null, null, limit, null));

    assertEquals(limit, same.value().task().limit());
    assertEquals(events, ChannelStoreTest.eventCount(db));
    assertEquals(
        "Only the accountable person changes the task's limit.",
        assertThrows(
                MessagingRefusedException.class,
                () ->
                    tasks.put(
                        bob,
                        tid,
                        new TaskStore.Change(
                            null, null, null, null, new Task.Limit(501L, 60L), null)))
            .getMessage());
    var raised =
        tasks.put(
            ada,
            tid,
            new TaskStore.Change(null, null, null, null, new Task.Limit(501L, 60L), null));
    assertEquals(new Task.Limit(501L, 60L), raised.value().task().limit());
  }

  @Test
  void aTaskThatIsDoneOrDroppedWaitsOnNobody() {
    var tid = openThread(ada, "t-closed-needs");
    tasks.put(ada, tid, new TaskStore.Change(null, null, bob, null, null, null));
    var claim = tasks.claim(carol, tid, "c-closed", false, PERSON);

    assertEquals(
        "A task that is done waits on nobody.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    tasks.put(
                        ada,
                        tid,
                        new TaskStore.Change(Task.Stage.DONE, null, bob, null, null, null)))
            .getMessage());
    assertEquals(bob, threads.thread(ada, tid).value().task().needs());

    var done =
        tasks.put(
            carol,
            tid,
            new TaskStore.Change(Task.Stage.DONE, null, null, null, null, claim.token()));

    assertNull(done.value().task().needs());
    assertNull(threads.thread(ada, tid).value().task().needs());
    assertEquals(
        "A task that is done waits on nobody.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, tid, new TaskStore.Change(null, null, bob, null, null, null)))
            .getMessage());
  }

  @Test
  void aChangeWithOneFieldRefusedWritesNoneOfIt() {
    var tid = openThread(ada, "t-atomic");
    tasks.put(ada, tid, emptyChange());
    var events = ChannelStoreTest.eventCount(db);

    assertThrows(
        MessagingConflictException.class,
        () ->
            tasks.put(
                ada, tid, new TaskStore.Change(Task.Stage.IN_REVIEW, bob, null, null, null, null)));

    var task = threads.thread(ada, tid).value().task();
    assertEquals(ada, task.accountable());
    assertEquals(Task.Stage.READY, task.stage());
    assertEquals(events, ChannelStoreTest.eventCount(db));
  }

  @Test
  void aClaimKeepsWhenItWasTakenThroughAChangeAndLosesItWithTheClaim() {
    var tid = openThread(ada, "t-claimed-at");
    tasks.put(ada, tid, emptyChange());
    var claim = tasks.claim(bob, tid, "c-at", false, PERSON);
    clock.set(START.plusSeconds(60));

    var waiting = tasks.put(ada, tid, new TaskStore.Change(null, null, carol, null, null, null));

    assertEquals(START, waiting.value().task().claimedAt());
    assertEquals(bob, waiting.value().task().claimant());
    assertEquals(START, threads.thread(ada, tid).value().task().claimedAt());

    var review =
        tasks.put(
            bob,
            tid,
            new TaskStore.Change(Task.Stage.IN_REVIEW, null, null, null, null, claim.token()));

    assertNull(review.value().task().claimedAt());
    assertNull(review.value().task().claimant());
  }

  @Test
  void onlyTheAccountablePersonSendsATaskBackFromReviewOrReopensIt() {
    for (var from : List.of(Task.Stage.IN_REVIEW, Task.Stage.DONE, Task.Stage.DROPPED)) {
      var tid = openThread(ada, "t-reopen-" + from.wire());
      tasks.put(ada, tid, emptyChange());
      if (from == Task.Stage.DROPPED) {
        tasks.put(ada, tid, stageOnly(from));
      } else {
        var claim = tasks.claim(bob, tid, "c-" + from.wire(), false, PERSON);
        tasks.put(bob, tid, new TaskStore.Change(from, null, null, null, null, claim.token()));
      }

      assertEquals(
          "Only the accountable person moves this task to ready.",
          assertThrows(
                  MessagingRefusedException.class,
                  () -> tasks.put(bob, tid, stageOnly(Task.Stage.READY)))
              .getMessage(),
          from.wire());
      assertEquals(
          Task.Stage.READY,
          tasks.put(ada, tid, stageOnly(Task.Stage.READY)).value().task().stage(),
          from.wire());
    }
  }

  @Test
  void onlyTheAccountablePersonPassesAReview() {
    var tid = openThread(ada, "t-pass-review");
    tasks.put(ada, tid, emptyChange());
    var claim = tasks.claim(bob, tid, "c-review", false, PERSON);
    tasks.put(
        bob,
        tid,
        new TaskStore.Change(Task.Stage.IN_REVIEW, null, null, null, null, claim.token()));

    assertEquals(
        "Only the accountable person moves this task to done.",
        assertThrows(
                MessagingRefusedException.class,
                () -> tasks.put(bob, tid, stageOnly(Task.Stage.DONE)))
            .getMessage());
    assertEquals(
        Task.Stage.DONE, tasks.put(ada, tid, stageOnly(Task.Stage.DONE)).value().task().stage());
  }

  @Test
  void aTaskWaitsForAsManyAsTheBoundAndNoMore() {
    var deps = new ArrayList<String>();
    for (var i = 0; i <= MessagingLimits.TASK_WAITS_MAX; i++) {
      var dep = openThread(ada, "t-dep-" + i);
      tasks.put(ada, dep, emptyChange());
      deps.add(dep);
    }
    var tid = openThread(ada, "t-many-waits");

    var atBound = tasks.put(ada, tid, waitsOnly(deps.subList(0, MessagingLimits.TASK_WAITS_MAX)));

    assertEquals(MessagingLimits.TASK_WAITS_MAX, atBound.value().task().waitsFor().size());
    assertEquals(
        "A task can wait for at most " + MessagingLimits.TASK_WAITS_MAX + " others.",
        assertThrows(IllegalArgumentException.class, () -> tasks.put(ada, tid, waitsOnly(deps)))
            .getMessage());
  }

  @Test
  void aClaimRetriedAfterTheTaskChangedIsStillTheSameClaim() {
    var tid = openThread(ada, "t-retry-after-change");
    tasks.put(ada, tid, emptyChange());
    var claim = tasks.claim(bob, tid, "c-retry", false, PERSON);
    tasks.put(ada, tid, new TaskStore.Change(null, null, carol, null, null, null));

    var retried = tasks.claim(bob, tid, "c-retry", false, PERSON);

    assertFalse(retried.created());
    assertEquals(claim.token(), retried.token());
  }

  @Test
  void aLapseInAThreadItsChannelSeesIsToldToTheChannel() {
    var tid = openThread(ada, "t-open-lapse");
    tasks.put(ada, tid, emptyChange());
    tasks.claim(bob, tid, "c-open-lapse", false, AGENT);
    told.clear();
    clock.set(START.plus(MessagingLimits.TASK_CLAIM_LAPSE));

    assertEquals(1, tasks.lapse());

    assertEquals(4, told.size());
    var sharedLapse = told.stream().filter(a -> a.personId() == null).toList();
    assertEquals(2, sharedLapse.size());
    sharedLapse.forEach(audience -> assertNull(audience.participants()));
    assertEquals(
        List.of(StreamLog.Audience.personOnly(bob), StreamLog.Audience.personOnly(ada)),
        told.stream().filter(a -> a.personId() != null).toList());
  }

  @Test
  void aBoardPageThatHoldsEveryTaskNamesNoNextPage() {
    for (var i = 0; i < 2; i++) {
      tasks.put(ada, openThread(ada, "t-full-page-" + i), emptyChange());
    }

    var page = new TaskBoard(db, log).page(ada, channelId, null, 2).value();

    assertEquals(2, page.cards().size());
    assertTrue(page.nextToken().isEmpty());
  }

  @Test
  void aPersonsClaimHasNoBoundAndNeverLapses() {
    var tid = openThread(ada, "t-person-claim");
    tasks.put(ada, tid, emptyChange());
    var claim = tasks.claim(bob, tid, "c-person", false, PERSON);

    assertNull(claim.lapsesAt());
    assertEquals(
        List.of("null"),
        db.query(
            "SELECT claim_lapses_at FROM thread_tasks WHERE thread_id = ?1",
            row -> String.valueOf(row.text(0)),
            tid));
    clock.set(START.plus(MessagingLimits.TASK_CLAIM_LAPSE.multipliedBy(30)));
    assertEquals(0, tasks.lapse());
    var later = tasks.put(ada, tid, new TaskStore.Change(null, null, null, null, null, null));
    assertEquals(bob, later.value().task().claimant(), "a write settles no lapse of it");
    assertEquals(Task.Stage.IN_PROGRESS, later.value().task().stage());
    var renewed = tasks.renew(bob, tid, null);
    assertNull(renewed.lapsesAt());
    assertEquals(claim.token(), renewed.token());
  }

  @Test
  void aPersonWritesToTheirClaimWithoutItsTokenAndAnyoneElseIsToldWhoHoldsIt() {
    var tid = openThread(ada, "t-tokenless");
    tasks.put(ada, tid, emptyChange());
    assertEquals(
        "Nobody holds this task.",
        assertThrows(MessagingConflictException.class, () -> tasks.release(bob, tid, null))
            .getMessage());
    var claim = tasks.claim(bob, tid, "c-tokenless", false, PERSON);

    for (var refused :
        List.<Runnable>of(
            () -> tasks.renew(carol, tid, null),
            () -> tasks.release(carol, tid, null),
            () -> tasks.put(carol, tid, stageOnly(Task.Stage.IN_REVIEW)))) {
      assertEquals(
          "Bob holds this task.",
          assertThrows(MessagingConflictException.class, refused::run).getMessage());
    }
    assertEquals(
        "The claim was lost.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.release(bob, tid, Ids.newId().toString()))
            .getMessage(),
        "a token sent is still checked");

    var review = tasks.put(bob, tid, stageOnly(Task.Stage.IN_REVIEW));
    assertEquals(Task.Stage.IN_REVIEW, review.value().task().stage());
    tasks.put(ada, tid, stageOnly(Task.Stage.READY));
    tasks.claim(bob, tid, "c-tokenless-2", false, PERSON);
    var released = tasks.release(bob, tid, null);
    assertEquals(Task.Stage.READY, released.value().task().stage());
    assertNull(released.value().task().claimant());

    var taken = tasks.claim(bob, tid, "c-tokenless-3", false, PERSON);
    tasks.claim(ada, tid, "c-take", true, PERSON);
    assertEquals(
        "Ada Lovelace holds this task.",
        assertThrows(MessagingConflictException.class, () -> tasks.release(bob, tid, null))
            .getMessage(),
        "the one taken over from is told who holds it now");
    assertEquals(
        "The claim was lost.",
        assertThrows(MessagingConflictException.class, () -> tasks.release(bob, tid, taken.token()))
            .getMessage());
    assertNoTokenInStreamEvents(List.of(claim.token(), taken.token()));
  }

  @Test
  void anAgentsClaimLapsesAndOnlyItsTokenWritesToIt() {
    var tid = openThread(ada, "t-agent-claim");
    tasks.put(ada, tid, emptyChange());
    var claim = tasks.claim(bob, tid, "c-agent", false, AGENT);

    assertEquals(START.plus(MessagingLimits.TASK_CLAIM_LAPSE), claim.lapsesAt());
    assertEquals(
        "A claim that lapses is written to with its claim_token.",
        assertThrows(IllegalArgumentException.class, () -> tasks.renew(bob, tid, null))
            .getMessage());
    assertEquals(
        "Bob holds this task.",
        assertThrows(MessagingConflictException.class, () -> tasks.release(carol, tid, null))
            .getMessage());
    clock.set(START.plusSeconds(60));
    assertEquals(
        START.plusSeconds(60).plus(MessagingLimits.TASK_CLAIM_LAPSE),
        tasks.renew(bob, tid, claim.token()).lapsesAt());
  }

  @Test
  void theAccountablePersonClosesAReadyTaskAndTakesAClaimedOneBack() {
    var tid = openThread(ada, "t-accountable-moves");
    tasks.put(ada, tid, new TaskStore.Change(null, null, carol, null, null, null));
    var done = tasks.put(ada, tid, stageOnly(Task.Stage.DONE));
    assertEquals(Task.Stage.DONE, done.value().task().stage());
    assertNull(done.value().task().needs(), "done waits on nobody");

    tasks.put(ada, tid, stageOnly(Task.Stage.READY));
    tasks.put(ada, tid, new TaskStore.Change(null, null, carol, null, null, null));
    var claim = tasks.claim(bob, tid, "c-back", false, PERSON);
    clock.set(START.plusSeconds(5));
    var back = tasks.put(ada, tid, stageOnly(Task.Stage.READY));

    var task = back.value().task();
    assertEquals(Task.Stage.READY, task.stage());
    assertNull(task.claimant());
    assertNull(task.claimedAt());
    assertEquals(carol, task.needs(), "taking it back keeps whom it waits on");
    assertEquals(START.plusSeconds(5), task.stageAt());
    assertEquals(
        List.of("ready|null|null|null|null"),
        db.query(
            "SELECT stage, claimant, claim_token, claim_client_id, claim_lapses_at"
                + " FROM thread_tasks WHERE thread_id = ?1",
            row ->
                String.join(
                    "|",
                    row.text(0),
                    String.valueOf(row.text(1)),
                    String.valueOf(row.text(2)),
                    String.valueOf(row.text(3)),
                    String.valueOf(row.text(4))),
            tid));
    assertEquals(
        "The claim was lost.",
        assertThrows(MessagingConflictException.class, () -> tasks.renew(bob, tid, claim.token()))
            .getMessage());
    var lastEvents = ChannelStoreTest.readEvents(db);
    assertEquals("task.changed", lastEvents.get(lastEvents.size() - 2).get("type"));
    assertEquals("counts.changed", lastEvents.getLast().get("type"));
  }

  @Test
  void aTaskOthersStillWaitForIsNeitherDroppedNorTakenOffTheBoard() {
    var dep = openThread(ada, "t-drop-dep");
    var waiter = openThread(ada, "t-drop-waiter");
    var settled = openThread(ada, "t-drop-settled");
    tasks.put(ada, dep, emptyChange());
    tasks.put(ada, waiter, waitsOnly(List.of(dep)));
    tasks.put(ada, settled, waitsOnly(List.of(dep)));
    tasks.put(ada, settled, stageOnly(Task.Stage.DROPPED));

    for (var refused :
        List.<Runnable>of(
            () -> tasks.put(ada, dep, stageOnly(Task.Stage.DROPPED)),
            () -> tasks.remove(ada, dep))) {
      assertEquals(
          "Other tasks wait for this one.",
          assertThrows(MessagingConflictException.class, refused::run).getMessage());
    }
    assertEquals(Task.Stage.READY, threads.thread(ada, dep).value().task().stage());

    tasks.put(ada, waiter, stageOnly(Task.Stage.DONE));
    var dropped = tasks.put(ada, dep, stageOnly(Task.Stage.DROPPED));
    assertEquals(Task.Stage.DROPPED, dropped.value().task().stage(), "done or dropped waiters");

    var events = ChannelStoreTest.eventCount(db);
    tasks.remove(ada, dep);
    var all = ChannelStoreTest.readEvents(db);
    var tail = all.subList((int) events, all.size());
    assertEquals(
        List.of("task.removed", "task.changed", "task.changed"),
        tail.stream().map(e -> e.get("type")).toList());
    assertEquals(
        List.of(waiter, settled).stream().sorted().toList(),
        tail.subList(1, 3).stream().map(e -> e.get("thread_id")).toList());
    for (var told : tail.subList(1, 3)) {
      assertEquals(List.of(), eventObject(told).get("waits_for"), "waits for it no more");
    }
    assertEquals(List.of(), threads.thread(ada, waiter).value().task().waitsFor());
  }

  @Test
  void noTaskThatIsNotDoneWaitsForADroppedOne() {
    var dropped = openThread(ada, "t-dropped-target");
    var waiter = openThread(ada, "t-dropped-waiter");
    var other = openThread(ada, "t-dropped-other");
    tasks.put(ada, dropped, emptyChange());
    tasks.put(ada, other, emptyChange());
    tasks.put(ada, waiter, waitsOnly(List.of(dropped)));
    tasks.put(ada, waiter, stageOnly(Task.Stage.DONE));
    tasks.put(ada, dropped, stageOnly(Task.Stage.DROPPED));

    assertEquals(
        "This task waits for a dropped task: stop waiting for it first.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, waiter, stageOnly(Task.Stage.READY)))
            .getMessage(),
        "a done task that waits for a dropped one is not reopened");
    assertEquals(Task.Stage.DONE, threads.thread(ada, waiter).value().task().stage());
    tasks.put(ada, waiter, stageOnly(Task.Stage.DROPPED));
    assertEquals(
        "This task waits for a dropped task: stop waiting for it first.",
        assertThrows(
                MessagingConflictException.class,
                () -> tasks.put(ada, waiter, stageOnly(Task.Stage.READY)))
            .getMessage(),
        "nor a dropped one");
    var reopened =
        tasks.put(
            ada, waiter, new TaskStore.Change(Task.Stage.READY, null, null, List.of(), null, null));
    assertEquals(Task.Stage.READY, reopened.value().task().stage(), "waiting for it no more");

    assertEquals(
        "Thread '" + dropped + "' is dropped, so no task waits for it.",
        assertThrows(
                IllegalArgumentException.class,
                () -> tasks.put(ada, other, waitsOnly(List.of(dropped))))
            .getMessage());
    var fresh = openThread(ada, "t-dropped-fresh");
    assertEquals(
        "Thread '" + dropped + "' is dropped, so no task waits for it.",
        assertThrows(
                IllegalArgumentException.class,
                () -> tasks.put(ada, fresh, waitsOnly(List.of(dropped))))
            .getMessage(),
        "nor on entering the board");
    assertNull(threads.thread(ada, fresh).value().task());
  }

  @Test
  void aTaskEntersEachStageAtTheMomentItMovesThereAndNoOtherChangeMovesIt() {
    var tid = openThread(ada, "t-stage-at");
    assertEquals(START, tasks.put(ada, tid, emptyChange()).value().task().stageAt());
    clock.set(START.plusSeconds(1));
    var changed = tasks.put(ada, tid, new TaskStore.Change(null, bob, null, null, null, null));
    assertEquals(START, changed.value().task().stageAt(), "a change of accountable");
    clock.set(START.plusSeconds(2));
    assertEquals(
        START.plusSeconds(2),
        tasks.claim(carol, tid, "c-at", false, PERSON).thread().task().stageAt());
    clock.set(START.plusSeconds(3));
    assertEquals(
        START.plusSeconds(2),
        tasks.claim(bob, tid, "c-take", true, PERSON).thread().task().stageAt(),
        "a take-over keeps the stage");
    clock.set(START.plusSeconds(4));
    assertEquals(START.plusSeconds(4), tasks.release(bob, tid, null).value().task().stageAt());
    assertEquals(
        DateTimeUtils.format(START.plusSeconds(4)),
        eventObject(ChannelStoreTest.readEvents(db).getLast()).get("stage_at"));
  }

  @Test
  void theBoardListsReadyThenInProgressThenInReviewThenDoneNewestFirstAndNeverDropped() {
    var ids = new ArrayList<String>();
    for (var i = 0; i < 7; i++) {
      ids.add(openThread(ada, "t-order-" + i));
    }
    tasks.put(ada, ids.get(0), emptyChange());
    tasks.put(ada, ids.get(1), emptyChange());
    clock.set(START.plusSeconds(1));
    tasks.put(ada, ids.get(2), emptyChange());
    tasks.put(ada, ids.get(3), emptyChange());
    tasks.put(ada, ids.get(4), emptyChange());
    tasks.put(ada, ids.get(5), emptyChange());
    tasks.put(ada, ids.get(6), emptyChange());
    clock.set(START.plusSeconds(2));
    tasks.put(ada, ids.get(3), stageOnly(Task.Stage.DONE));
    tasks.claim(bob, ids.get(4), "c-order", false, PERSON);
    tasks.put(ada, ids.get(5), stageOnly(Task.Stage.DROPPED));
    clock.set(START.plusSeconds(3));
    tasks.claim(bob, ids.get(6), "c-order-2", false, PERSON);
    tasks.put(bob, ids.get(6), stageOnly(Task.Stage.IN_REVIEW));

    var tiedAtStart = List.of(ids.get(0), ids.get(1)).stream().sorted(Comparator.reverseOrder());
    var expected = new ArrayList<String>();
    expected.add(ids.get(2));
    tiedAtStart.forEach(expected::add);
    expected.addAll(List.of(ids.get(4), ids.get(6), ids.get(3)));
    var board = new TaskBoard(db, log);
    var whole = board.page(ada, channelId, null, 50).value();
    assertEquals(expected, whole.cards().stream().map(c -> c.thread().id()).toList());
    var paged = new ArrayList<String>();
    String token = null;
    do {
      var page = board.page(ada, channelId, token, 1).value();
      page.cards().forEach(card -> paged.add(card.thread().id()));
      token = page.nextToken().orElse(null);
    } while (token != null);
    assertEquals(expected, paged, "a page at a time reads the same order");
  }

  @Test
  void subMillisecondStageEntriesOrderByThreadIdDescAndUseBoardIndex() {
    var t1 = openThread(ada, "t-subms-1");
    var t2 = openThread(ada, "t-subms-2");
    var t3 = openThread(ada, "t-subms-3");
    assertTrue(t2.compareTo(t1) > 0 && t3.compareTo(t2) > 0, "UUIDv7 ids increase monotonically");

    // Assign sub-millisecond timestamps in reverse of thread_id order so a sub-millisecond sort
    // would produce [t1, t2, t3], whereas WIRE.md 4g millisecond truncation produces [t3, t2, t1].
    clock.set(Instant.parse("2026-11-11T09:00:00.656999999Z"));
    var r1 = tasks.put(ada, t1, emptyChange()).value().task();
    clock.set(Instant.parse("2026-11-11T09:00:00.656111111Z"));
    var r2 = tasks.put(ada, t2, emptyChange()).value().task();
    clock.set(Instant.parse("2026-11-11T09:00:00.656000001Z"));
    var r3 = tasks.put(ada, t3, emptyChange()).value().task();
    assertEquals(Instant.parse("2026-11-11T09:00:00.656Z"), r1.stageAt());
    assertEquals(r1.stageAt(), r2.stageAt(), "stage_at truncates to millisecond precision");
    assertEquals(r1.stageAt(), r3.stageAt(), "stage_at truncates to millisecond precision");

    var board = new TaskBoard(db, log);
    var expected = List.of(t3, t2, t1);
    assertEquals(
        expected,
        board.page(ada, channelId, null, 50).value().cards().stream()
            .map(c -> c.thread().id())
            .toList());
    assertEquals(
        expected,
        board.tasks(ada, null, 50, false).value().cards().stream()
            .map(c -> c.thread().id())
            .toList());

    // Page 1 card at a time across both /board and /v1/tasks using before cursor.
    var boardPage1 = board.page(ada, channelId, null, 1).value();
    var boardPage2 = board.page(ada, channelId, boardPage1.nextToken().orElseThrow(), 1).value();
    var boardPage3 = board.page(ada, channelId, boardPage2.nextToken().orElseThrow(), 1).value();
    assertEquals(List.of(t3), boardPage1.cards().stream().map(c -> c.thread().id()).toList());
    assertEquals(List.of(t2), boardPage2.cards().stream().map(c -> c.thread().id()).toList());
    assertEquals(List.of(t1), boardPage3.cards().stream().map(c -> c.thread().id()).toList());
    assertTrue(boardPage3.nextToken().isEmpty());

    var tasksPage1 = board.tasks(ada, null, 1, false).value();
    var tasksPage2 = board.tasks(ada, tasksPage1.nextToken().orElseThrow(), 1, false).value();
    var tasksPage3 = board.tasks(ada, tasksPage2.nextToken().orElseThrow(), 1, false).value();
    assertEquals(List.of(t3), tasksPage1.cards().stream().map(c -> c.thread().id()).toList());
    assertEquals(List.of(t2), tasksPage2.cards().stream().map(c -> c.thread().id()).toList());
    assertEquals(List.of(t1), tasksPage3.cards().stream().map(c -> c.thread().id()).toList());
    assertTrue(tasksPage3.nextToken().isEmpty());

    // Verify EXPLAIN QUERY PLAN uses board indexes with zero table SCAN (except bounded CO-ROUTINE
    // s) and zero TEMP B-TREE.
    for (var sql :
        List.of(
            TaskBoard.BOARD_FIRST_PAGE_SQL,
            TaskBoard.BOARD_BEFORE_PAGE_SQL,
            TaskBoard.ALL_TASKS_FIRST_PAGE_SQL,
            TaskBoard.ALL_TASKS_BEFORE_PAGE_SQL)) {
      var isAll =
          sql.equals(TaskBoard.ALL_TASKS_FIRST_PAGE_SQL)
              || sql.equals(TaskBoard.ALL_TASKS_BEFORE_PAGE_SQL);
      var details =
          db.query(
              "EXPLAIN QUERY PLAN " + sql,
              row -> row.text(3),
              sql.contains("?6")
                  ? new Object[] {
                    isAll ? 0L : channelId, ada, 3L, DateTimeUtils.toMillis(START), t2, 2
                  }
                  : new Object[] {isAll ? 0L : channelId, ada, 2});
      var plan = String.join("\n", details);
      assertTrue(
          plan.contains("USING INDEX idx_thread_tasks_"), "expected board index search:\n" + plan);
      assertTrue(
          details.stream().noneMatch(d -> d.startsWith("SCAN ") && !d.equals("SCAN s")),
          "unexpected table SCAN:\n" + plan);
      assertFalse(plan.contains("USE TEMP B-TREE"), "unexpected TEMP B-TREE:\n" + plan);
    }
  }

  @Test
  void openAskTargetIncludedInTasksPageTaskChangedLapseAndThreadDetailPeople() {
    var tid = openThread(ada, "t-ask-people");
    var untasked = threads.threadDetail(ada, tid).value();
    assertEquals(List.of(), untasked.people(), "thread without task emits no people");

    // Put task on board (accountable = ada) and attach an open turn with an ask targeting carol.
    tasks.put(ada, tid, emptyChange());
    db.execute(
        "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to, since)"
            + " VALUES (?1, 1, 'claude-code', 'sess-1', 1, 1, ?2)",
        tid,
        START);
    db.execute(
        "INSERT INTO messages"
            + " (thread_id, seq, client_id, author_id, kind, text, turn, detail, at, event)"
            + " VALUES (?1, 2, 'ask-1', 'claude-code', 'ask', 'Proceed?', 1, ?2, ?3, 0)",
        tid,
        "{\"ask\":{\"to\":\""
            + carol
            + "\",\"state\":\"open\",\"request\":{\"type\":\"question\"}}}",
        START);
    db.execute("UPDATE threads SET last_seq = 2 WHERE id = ?1", tid);

    var expectedAdaCarol =
        List.of(
                new TaskBoard.PersonName(ada, "Ada Lovelace"),
                new TaskBoard.PersonName(carol, "Carol"))
            .stream()
            .sorted(Comparator.comparing(TaskBoard.PersonName::id))
            .toList();

    // GET /v1/tasks resolves carol (from thread.ask.to) alongside ada.
    var board = new TaskBoard(db, log);
    var page = board.tasks(ada, null, 50, false).value();
    assertEquals(expectedAdaCarol, page.people());

    // task.changed on claim resolves ada, bob (claimant), and carol (ask.to).
    tasks.claim(bob, tid, "claim-ask-people", false, AGENT);
    @SuppressWarnings("unchecked")
    var claimPeople =
        (List<Map<String, Object>>)
            eventObject(
                    ChannelStoreTest.readEvents(db).stream()
                        .filter(e -> "task.changed".equals(e.get("type")))
                        .reduce((first, second) -> second)
                        .orElseThrow())
                .get("people");
    assertEquals(
        List.of(ada, bob, carol).stream().sorted().toList(),
        claimPeople.stream().map(p -> p.get("id").toString()).toList());

    // task.changed on lapse also resolves carol (ask.to).
    clock.set(START.plus(MessagingLimits.TASK_CLAIM_LAPSE).plusSeconds(1));
    assertEquals(1, tasks.lapse());
    @SuppressWarnings("unchecked")
    var lapsePeople =
        (List<Map<String, Object>>)
            eventObject(
                    ChannelStoreTest.readEvents(db).stream()
                        .filter(e -> "task.changed".equals(e.get("type")))
                        .reduce((first, second) -> second)
                        .orElseThrow())
                .get("people");
    assertEquals(
        List.of(ada, carol).stream().sorted().toList(),
        lapsePeople.stream().map(p -> p.get("id").toString()).toList());

    // Single-thread read resolves carol even after carol is disabled.
    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?1", carol);
    var detail = threads.threadDetail(ada, tid).value();
    assertEquals(expectedAdaCarol, detail.people());

    // Non-person ask.to (e.g. an agent harness id) is cleanly ignored without error or bogus entry.
    var nonPersonTid = openThread(ada, "t-ask-non-person");
    tasks.put(ada, nonPersonTid, emptyChange());
    db.execute(
        "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to, since)"
            + " VALUES (?1, 1, 'claude-code', 'sess-2', 1, 1, ?2)",
        nonPersonTid,
        START);
    db.execute(
        "INSERT INTO messages"
            + " (thread_id, seq, client_id, author_id, kind, text, turn, detail, at, event)"
            + " VALUES (?1, 2, 'ask-2', 'claude-code', 'ask', 'Ping?', 1, ?2, ?3, 0)",
        nonPersonTid,
        "{\"ask\":{\"to\":\"claude-code\",\"state\":\"open\",\"request\":{\"type\":\"question\"}}}",
        START);
    db.execute("UPDATE threads SET last_seq = 2 WHERE id = ?1", nonPersonTid);
    assertEquals(
        List.of(new TaskBoard.PersonName(ada, "Ada Lovelace")),
        threads.threadDetail(ada, nonPersonTid).value().people());
    assertEquals(expectedAdaCarol, board.tasks(ada, null, 50, false).value().people());
  }

  private static String malformed(String field) {
    return assertThrows(
            IllegalArgumentException.class,
            () -> MessagingLimits.requirePersonId("not a person", field))
        .getMessage();
  }

  private String openThread(String owner, String clientId) {
    return threads
        .createThread(
            owner,
            channelId,
            clientId,
            "Title " + clientId,
            "opening",
            ThreadStore.Visibility.CHANNEL,
            List.of())
        .value()
        .id();
  }

  private String restrictedThread(String owner, String clientId) {
    return threads
        .createThread(
            owner,
            channelId,
            clientId,
            "Secret " + clientId,
            "shh",
            ThreadStore.Visibility.RESTRICTED,
            List.of())
        .value()
        .id();
  }

  private void assertNoTokenInStreamEvents(List<String> tokens) {
    var payloads = db.query("SELECT payload FROM stream_events", row -> row.text(0));
    for (var payload : payloads) {
      assertFalse(
          payload.contains("claim_token"), "claim_token must never appear in stream_events");
      assertFalse(
          payload.contains("claim_lapses_at"),
          "claim_lapses_at must never appear in stream_events");
      for (var token : tokens) {
        assertFalse(payload.contains(token), "token leaked into stream_events: " + payload);
      }
    }
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> eventObject(Map<String, Object> row) {
    return (Map<String, Object>) YamlUtil.parseMap((String) row.get("payload")).get("object");
  }

  private static TaskStore.Change emptyChange() {
    return new TaskStore.Change(null, null, null, null, null, null);
  }

  private static TaskStore.Change stageOnly(Task.Stage stage) {
    return new TaskStore.Change(stage, null, null, null, null, null);
  }

  private static TaskStore.Change waitsOnly(List<String> waitsFor) {
    return new TaskStore.Change(null, null, null, waitsFor, null, null);
  }
}
