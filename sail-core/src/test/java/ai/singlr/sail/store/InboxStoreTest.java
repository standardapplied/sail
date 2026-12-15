/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

/**
 * A person's inbox as they read it and what they do to it: the page, a snooze until an instant or
 * the next reply and the pass that ends it, a done, and the absence of anything not theirs.
 */
class InboxStoreTest extends InboxWorld {

  @Test
  void everyReadAndWriteOfAnInboxAnswersOnlyItemsWhoseThreadItsPersonSeesNow() {
    var secret = plainThread("t-secret", ThreadStore.Visibility.RESTRICTED);
    db.execute(
        "INSERT INTO inbox_items (id, person_id, thread_id, channel_id, cause, kind, text, at)"
            + " VALUES ('00000000-0000-7000-8000-0000000000aa', ?1, ?2, ?3, 'mention',"
            + " 'mention', 'Not yours to read.', 1)",
        bob,
        secret.id(),
        channelId);
    var stray = "00000000-0000-7000-8000-0000000000aa";

    assertEquals(List.of(), items(bob));
    assertEquals(0L, inbox.page(bob, null, null).value().open());
    assertEquals(0L, channels.me(bob).value().inboxOpen());
    assertThrows(MessagingNotFoundException.class, () -> inbox.done(bob, stray));
    assertThrows(
        MessagingNotFoundException.class,
        () -> inbox.snooze(bob, stray, new InboxItem.NextReply()));
  }

  @Test
  void anotherPersonsItemIsTheSameAbsenceAsNoneAnAdminsNoDifferently() {
    var thread = plainThread("t-other", ThreadStore.Visibility.CHANNEL);
    mention(thread, "m1", "For Bob.", bob);
    var bobs = items(bob).getFirst();

    var refusal = assertThrows(MessagingNotFoundException.class, () -> inbox.done(ada, bobs.id()));
    assertEquals("That item is not in your inbox.", refusal.getMessage());
    assertThrows(
        MessagingNotFoundException.class,
        () -> inbox.snooze(carol, bobs.id(), new InboxItem.NextReply()));
    assertEquals(List.of(), items(ada));
    assertEquals(1, items(bob).size());
    assertThrows(
        IllegalArgumentException.class, () -> inbox.done(bob, "not-an-id"), "an id is a UUID");
    assertEquals(
        "until must be in the future.",
        assertThrows(
                IllegalArgumentException.class,
                () -> inbox.snooze(ada, bobs.id(), new InboxItem.Until(AT)))
            .getMessage(),
        "a snooze is refused for its instant before anything is looked up");
  }

  @Test
  void aSnoozeUntilAnInstantTakesTheItemFromTheOpenCountUntilThePassOpensIt() {
    var thread = plainThread("t-snooze", ThreadStore.Visibility.CHANNEL);
    mention(thread, "m1", "Later.", bob);
    var item = items(bob).getFirst();
    var until = AT.plus(Duration.ofHours(2));
    told.clear();

    var snoozed = inbox.snooze(bob, item.id(), new InboxItem.Until(until)).value();

    assertEquals(new InboxItem.Until(until), snoozed.item().snoozed());
    assertEquals(0L, snoozed.open());
    assertEquals(0L, channels.me(bob).value().inboxOpen());
    var wire = InboxHeard.object(told.inbox(bob).getFirst());
    assertEquals("snoozed", wire.get("state"));
    assertEquals(DateTimeUtils.format(until), wire.get("snoozed_until"));
    assertEquals(0, wire.get("inbox_open"));

    told.clear();
    var again = inbox.snooze(bob, item.id(), new InboxItem.Until(until));
    assertEquals(snoozed, again.value());
    assertEquals(List.of(), told.types(bob), "a snooze as it stands writes nothing");

    assertEquals(
        "until must be in the future.",
        assertThrows(
                IllegalArgumentException.class,
                () -> inbox.snooze(bob, item.id(), new InboxItem.Until(AT)))
            .getMessage());

    clock.set(until.minusMillis(1));
    assertEquals(0, inbox.wake());
    clock.set(until);
    var afterRestart = new InboxStore(db, log, clock::get);
    assertEquals(1, afterRestart.wake());
    assertTrue(items(bob).getFirst().open());
    assertEquals(1L, channels.me(bob).value().inboxOpen());
    assertEquals(List.of(StreamLog.EventType.INBOX_CHANGED), told.types(bob));
    assertEquals("open", InboxHeard.object(told.inbox(bob).getFirst()).get("state"));
    assertEquals(0, afterRestart.wake());
  }

  @Test
  void theWakePassOpensEverySnoozeDueInBatches() {
    var thread = plainThread("t-many", ThreadStore.Visibility.CHANNEL);
    var total = MessagingLimits.INBOX_WAKE_BATCH + 3;
    for (var i = 0; i < total; i++) {
      tasks.put(
          ada,
          plainThread("t-w" + i, ThreadStore.Visibility.CHANNEL).id(),
          change(null, null, bob));
    }
    mention(thread, "m1", "One more.", bob);
    var page = inbox.page(bob, null, MessagingLimits.PAGE_MAX).value();
    var all = new ArrayList<>(page.items());
    all.addAll(
        inbox.page(bob, page.nextToken().orElseThrow(), MessagingLimits.PAGE_MAX).value().items());
    assertEquals(total + 1, all.size());
    for (var item : all) {
      inbox.snooze(bob, item.id(), new InboxItem.Until(AT.plusSeconds(60)));
    }
    clock.set(AT.plusSeconds(60));

    told.clear();
    assertEquals(MessagingLimits.INBOX_WAKE_BATCH, inbox.wake());
    var woken =
        told.inbox(bob).stream().map(each -> InboxHeard.object(each).get("inbox_open")).toList();
    assertEquals(1, woken.getFirst(), "each item woken counts itself and those woken before it");
    assertEquals(MessagingLimits.INBOX_WAKE_BATCH, woken.getLast());
    assertEquals(total + 1 - MessagingLimits.INBOX_WAKE_BATCH, inbox.wake());
    assertEquals(0, inbox.wake());
    assertEquals((long) total + 1, channels.me(bob).value().inboxOpen());
  }

  @Test
  void aSnoozeToTheNextReplyEndsAtTheNextMessageBySomeoneElse() {
    var thread = plainThread("t-reply", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, thread.id(), change(null, null, bob));
    var item = items(bob).getFirst();

    var snoozed = inbox.snooze(bob, item.id(), new InboxItem.NextReply()).value();
    assertEquals(new InboxItem.NextReply(), snoozed.item().snoozed());
    assertEquals("next_reply", MessagingObjects.inboxObject(snoozed.item()).get("snoozed_until"));

    messages.postMessage(bob, thread.id(), "b1", "Mine.", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(new InboxItem.NextReply(), items(bob).getFirst().snoozed());
    told.clear();

    messages.postMessage(ada, thread.id(), "a1", "Yours.", ThreadMessages.ReplyWhen.NOW, List.of());

    assertTrue(items(bob).getFirst().open());
    assertEquals(List.of(StreamLog.EventType.INBOX_CHANGED), told.types(bob));
    assertEquals(1, InboxHeard.object(told.inbox(bob).getFirst()).get("inbox_open"));
  }

  @Test
  void doneMarksTheItemDoneIdempotentlyAndEmitsInboxChanged() {
    var thread = plainThread("t-done", ThreadStore.Visibility.CHANNEL);
    mention(thread, "m1", "Done with.", bob);
    var item = items(bob).getFirst();
    assertEquals("Work", item.threadTitle());
    assertTrue(item.unread());
    told.clear();

    var done = inbox.done(bob, item.id());

    assertEquals(InboxItem.State.DONE, done.value().item().state());
    assertEquals(AT, done.value().item().doneAt());
    assertEquals(0L, done.value().open());
    assertEquals(log.position(), done.seq());
    assertEquals(List.of(StreamLog.EventType.INBOX_CHANGED), told.types(bob));
    var wire = InboxHeard.object(told.inbox(bob).getFirst());
    assertEquals("done", wire.get("state"));
    assertEquals(DateTimeUtils.format(AT), wire.get("done_at"));
    assertEquals("Work", wire.get("thread_title"));
    assertEquals(true, wire.get("unread"));
    assertEquals(0, wire.get("inbox_open"));
    assertEquals(
        StreamLog.Audience.person(channelId, thread.id(), bob),
        told.inbox(bob).getFirst().audience());

    // Idempotent second :done writes nothing and answers as it is
    told.clear();
    var again = inbox.done(bob, item.id());
    assertEquals(done.value(), again.value());
    assertEquals(done.seq(), again.seq());
    assertEquals(List.of(), told.types(bob));
    assertThrows(
        MessagingNotFoundException.class,
        () -> inbox.snooze(bob, item.id(), new InboxItem.NextReply()));
  }

  @Test
  void aWaitAndAReviewAreMarkedDoneAndTheirTaskStaysAsItWas() {
    var waited = plainThread("t-waited", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, waited.id(), change(null, null, bob));
    var reviewed = plainThread("t-reviewed", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, reviewed.id(), change(null, bob, null));
    tasks.claim(carol, reviewed.id(), "cl-1", false, TaskStore.Claimer.PERSON);
    tasks.put(carol, reviewed.id(), change(Task.Stage.IN_REVIEW, null, null));
    var held = items(bob);
    assertEquals(
        List.of(InboxItem.Kind.REVIEW, InboxItem.Kind.WAITS),
        held.stream().map(InboxItem::kind).toList());

    for (var item : held) {
      inbox.done(bob, item.id());
    }

    assertEquals(List.of(), items(bob));
    assertEquals(bob, threads.thread(bob, waited.id()).value().task().needs());
    assertEquals(Task.Stage.IN_REVIEW, threads.thread(bob, reviewed.id()).value().task().stage());
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aDoneAndASnoozeAtOnceLeaveTheItemDoneWhicheverCommitsFirst() throws Exception {
    var thread = plainThread("t-race", ThreadStore.Visibility.CHANNEL);
    mention(thread, "m1", "Race.", bob);
    var item = items(bob).getFirst();
    var start = new CountDownLatch(1);
    try (var pool = Executors.newFixedThreadPool(2)) {
      var done =
          pool.submit(
              () -> {
                start.await();
                return inbox.done(bob, item.id());
              });
      var snooze =
          pool.submit(
              () -> {
                start.await();
                try {
                  return inbox.snooze(bob, item.id(), new InboxItem.NextReply());
                } catch (MessagingNotFoundException afterTheDone) {
                  return null;
                }
              });
      start.countDown();
      assertNotNull(done.get(10, TimeUnit.SECONDS));
      snooze.get(10, TimeUnit.SECONDS);
    }

    assertEquals(List.of(), items(bob));
    assertEquals(
        StreamLog.EventType.INBOX_CHANGED,
        told.inbox(bob).getLast().event().type(),
        "the done is the last thing Bob is told");
    assertEquals("done", InboxHeard.object(told.inbox(bob).getLast()).get("state"));
  }

  @Test
  void theInboxListsOpenItemsBeforeSnoozedOnesEachTheLatestFirstAPageAtATime() {
    var ids = new ArrayList<String>();
    for (var i = 0; i < 4; i++) {
      clock.set(AT.plusSeconds(i));
      var thread =
          threads
              .createThread(
                  ada,
                  channelId,
                  "t-" + i,
                  "Work " + i,
                  "go",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      tasks.put(ada, thread.id(), change(null, null, bob));
      ids.add(
          items(bob).stream()
              .filter(item -> item.threadId().equals(thread.id()))
              .findFirst()
              .orElseThrow()
              .id());
    }
    inbox.snooze(bob, ids.get(3), new InboxItem.NextReply());
    inbox.snooze(bob, ids.get(1), new InboxItem.NextReply());

    var first = inbox.page(bob, null, 1).value();
    assertEquals(List.of(ids.get(2)), first.items().stream().map(InboxItem::id).toList());
    assertEquals(2L, first.open());
    var second = inbox.page(bob, first.nextToken().orElseThrow(), 2).value();
    assertEquals(
        List.of(ids.get(0), ids.get(3)), second.items().stream().map(InboxItem::id).toList());
    var third = inbox.page(bob, second.nextToken().orElseThrow(), 2).value();
    assertEquals(List.of(ids.get(1)), third.items().stream().map(InboxItem::id).toList());
    assertTrue(third.nextToken().isEmpty());
    assertEquals(
        "Page token must be a valid opaque cursor.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    inbox.page(
                        bob,
                        PageToken.encodePosition(
                            PageToken.Scope.BOARD, new PageToken.Position(2L, 1L, ids.getFirst())),
                        2))
            .getMessage());
    assertThrows(IllegalArgumentException.class, () -> inbox.page(bob, null, 0));
  }

  @Test
  void donePageListsNewestDoneFirstExcludesExpiredAndPrunesBeyondRetentionAndCap() {
    var ids = new ArrayList<String>();
    for (var i = 0; i < 3; i++) {
      clock.set(AT.plusSeconds(i));
      var t = plainThread("t-dp-" + i, ThreadStore.Visibility.CHANNEL);
      mention(t, "m-" + i, "Item " + i, bob);
      var item =
          items(bob).stream().filter(x -> x.threadId().equals(t.id())).findFirst().orElseThrow();
      ids.add(item.id());
    }
    clock.set(AT.plusSeconds(10));
    inbox.done(bob, ids.get(0));
    clock.set(AT.plusSeconds(20));
    inbox.done(bob, ids.get(2));
    clock.set(AT.plusSeconds(30));
    inbox.done(bob, ids.get(1));

    var p1 = inbox.page(bob, InboxStore.Filter.DONE, null, 2).value();
    assertEquals(List.of(ids.get(1), ids.get(2)), p1.items().stream().map(InboxItem::id).toList());
    assertEquals(0L, p1.open());
    var p2 = inbox.page(bob, InboxStore.Filter.DONE, p1.nextToken().orElseThrow(), 2).value();
    assertEquals(List.of(ids.get(0)), p2.items().stream().map(InboxItem::id).toList());
    assertTrue(p2.nextToken().isEmpty());

    // Active cursor is rejected on done page and vice versa
    assertThrows(
        IllegalArgumentException.class,
        () -> inbox.page(bob, InboxStore.Filter.ACTIVE, p1.nextToken().orElseThrow(), 2));

    // Advance clock past 30 days for item 0 only (item 0 done at +10s, item 2 at +20s)
    clock.set(AT.plusSeconds(10).plus(MessagingLimits.INBOX_DONE_RETENTION).plusSeconds(1));
    var afterExpiry = inbox.page(bob, InboxStore.Filter.DONE, null, 10).value();
    assertEquals(
        List.of(ids.get(1), ids.get(2)), afterExpiry.items().stream().map(InboxItem::id).toList());
    assertThrows(MessagingNotFoundException.class, () -> inbox.done(bob, ids.get(0)));
    assertThrows(MessagingNotFoundException.class, () -> inbox.reopen(bob, ids.get(0)));

    // Marking another item done prunes expired items and trims beyond INBOX_DONE_MAX (200)
    var base = clock.get();
    var extraIds = new ArrayList<String>();
    for (var i = 0; i < MessagingLimits.INBOX_DONE_MAX + 5; i++) {
      clock.set(base.plusMillis(i + 1L));
      var t = plainThread("t-cap-" + i, ThreadStore.Visibility.CHANNEL);
      mention(t, "mc-" + i, "Cap " + i, bob);
      var id =
          items(bob).stream()
              .filter(x -> x.threadId().equals(t.id()))
              .findFirst()
              .orElseThrow()
              .id();
      inbox.done(bob, id);
      extraIds.add(id);
    }
    var remaining =
        db.queryOne(
                "SELECT COUNT(*) FROM inbox_items WHERE person_id = ?1 AND state = 'done'",
                row -> row.integer(0),
                bob)
            .orElseThrow();
    assertEquals(MessagingLimits.INBOX_DONE_MAX, remaining);
    var newest = inbox.page(bob, InboxStore.Filter.DONE, null, 1).value();
    assertEquals(extraIds.getLast(), newest.items().getFirst().id());
  }

  @Test
  void reopenRestoresDoneOrSnoozedIsIdempotentOnOpenAndRefusesEndedCauses() {
    // 1. Mention: done -> reopen -> idempotent reopen on open
    var mentionThread = plainThread("t-reopen-m", ThreadStore.Visibility.CHANNEL);
    mention(mentionThread, "m1", "Check this.", bob);
    var mentionItem = items(bob).getFirst();
    inbox.done(bob, mentionItem.id());
    told.clear();

    var reopened = inbox.reopen(bob, mentionItem.id());
    assertTrue(reopened.value().item().open());
    assertEquals(1L, reopened.value().open());
    assertEquals(List.of(StreamLog.EventType.INBOX_CHANGED), told.types(bob));
    assertEquals("open", InboxHeard.object(told.inbox(bob).getFirst()).get("state"));

    // Idempotent reopen on already-open item
    told.clear();
    var noop = inbox.reopen(bob, mentionItem.id());
    assertEquals(reopened.value(), noop.value());
    assertEquals(List.of(), told.types(bob));

    // Snoozed -> reopen
    inbox.snooze(bob, mentionItem.id(), new InboxItem.NextReply());
    told.clear();
    var fromSnooze = inbox.reopen(bob, mentionItem.id());
    assertTrue(fromSnooze.value().item().open());
    assertEquals(1L, fromSnooze.value().open());
    assertEquals(List.of(StreamLog.EventType.INBOX_CHANGED), told.types(bob));

    // Another person gets 404
    assertThrows(MessagingNotFoundException.class, () -> inbox.reopen(ada, mentionItem.id()));

    // Newer mention while previous is done -> reopening old done mention refuses 409
    inbox.done(bob, mentionItem.id());
    mention(mentionThread, "m2", "Newer mention.", bob);
    var dupRefusal =
        assertThrows(MessagingConflictException.class, () -> inbox.reopen(bob, mentionItem.id()));
    assertEquals(InboxStore.NEWER_ITEM_EXISTS, dupRefusal.getMessage());

    // 2. Review: done -> task leaves in_review -> reopen refuses 409
    var reviewThread = plainThread("t-reopen-r", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, reviewThread.id(), change(null, bob, null));
    tasks.claim(carol, reviewThread.id(), "cl-r", false, TaskStore.Claimer.PERSON);
    tasks.put(carol, reviewThread.id(), change(Task.Stage.IN_REVIEW, null, null));
    var reviewItem =
        items(bob).stream()
            .filter(i -> i.threadId().equals(reviewThread.id()))
            .findFirst()
            .orElseThrow();
    inbox.done(bob, reviewItem.id());
    // Still in review -> can reopen
    assertTrue(inbox.reopen(bob, reviewItem.id()).value().item().open());
    inbox.done(bob, reviewItem.id());
    // Task moves out of review -> cannot reopen
    tasks.put(bob, reviewThread.id(), change(Task.Stage.DONE, null, null));
    var reviewEnded =
        assertThrows(MessagingConflictException.class, () -> inbox.reopen(bob, reviewItem.id()));
    assertEquals(InboxStore.REVIEW_ENDED, reviewEnded.getMessage());

    // 3. Waits: done -> task stops waiting on bob -> reopen refuses 409
    var waitThread = plainThread("t-reopen-w", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, waitThread.id(), change(null, null, bob));
    var waitItem =
        items(bob).stream()
            .filter(i -> i.threadId().equals(waitThread.id()))
            .findFirst()
            .orElseThrow();
    inbox.done(bob, waitItem.id());
    tasks.put(ada, waitThread.id(), change(null, null, MessagingLimits.TASK_NEEDS_NOBODY));
    var waitEnded =
        assertThrows(MessagingConflictException.class, () -> inbox.reopen(bob, waitItem.id()));
    assertEquals(InboxStore.WAITS_ENDED, waitEnded.getMessage());
  }

  @Test
  void inboxItemsCarryThreadTitleAndPerPersonUnreadState() {
    var thread = plainThread("t-unread", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, thread.id(), change(null, null, bob));
    var beforeRead = items(bob).getFirst();
    assertEquals("Work", beforeRead.threadTitle());
    assertTrue(beforeRead.unread());

    // Channel-level read advances read_through without writing thread_reads -> unread becomes false
    channels.readChannel(bob, channelId, log.position());
    var afterChannelRead = items(bob).getFirst();
    assertEquals("Work", afterChannelRead.threadTitle());
    assertEquals(false, afterChannelRead.unread());

    // A new post in the thread flips unread back to true
    messages.postMessage(
        ada, thread.id(), "m-after-ch-read", "Follow-up.", ThreadMessages.ReplyWhen.NOW, List.of());
    var afterNewPost = items(bob).getFirst();
    assertEquals("Work", afterNewPost.threadTitle());
    assertTrue(afterNewPost.unread());

    // Thread-level read marks it read again
    channels.readThread(bob, thread.id(), 2L);
    var afterThreadRead = items(bob).getFirst();
    assertEquals("Work", afterThreadRead.threadTitle());
    assertEquals(false, afterThreadRead.unread());
  }

  @Test
  void sameMillisecondDoneBurstNeverSelfEvictsNewlyDoneItem() {
    // Seed 200 done items at AT with high lexicographical UUIDs ("ffff...")
    for (var i = 0; i < MessagingLimits.INBOX_DONE_MAX; i++) {
      var t = plainThread("t-burst-" + i, ThreadStore.Visibility.CHANNEL);
      var highId = String.format("ffffffff-ffff-7fff-8fff-%012d", i + 1);
      db.execute(
          "INSERT INTO inbox_items"
              + " (id, person_id, thread_id, channel_id, cause, kind, text, at, state, done_at)"
              + " VALUES (?1, ?2, ?3, ?4, 'mention', 'mention', 'old', ?5, 'done', ?5)",
          highId,
          bob,
          t.id(),
          channelId,
          AT);
    }
    // Insert one open item with the lowest possible UUID ("0000...") and mark it done at the same
    // AT
    var latestThread = plainThread("t-burst-latest", ThreadStore.Visibility.CHANNEL);
    var lowId = "00000000-0000-7000-8000-000000000001";
    db.execute(
        "INSERT INTO inbox_items"
            + " (id, person_id, thread_id, channel_id, cause, kind, text, at, state)"
            + " VALUES (?1, ?2, ?3, ?4, 'mention', 'mention', 'just done', ?5, 'open')",
        lowId,
        bob,
        latestThread.id(),
        channelId,
        AT);

    var done = inbox.done(bob, lowId);
    assertEquals(InboxItem.State.DONE, done.value().item().state());
    // Newly-done item must NOT have been evicted by PRUNE_EXCESS_DONE_SQL
    assertEquals(
        1L,
        db.queryOne(
                "SELECT COUNT(*) FROM inbox_items WHERE id = ?1 AND state = 'done'",
                row -> row.integer(0),
                lowId)
            .orElseThrow());
    assertEquals(
        MessagingLimits.INBOX_DONE_MAX,
        db.queryOne(
                "SELECT COUNT(*) FROM inbox_items WHERE person_id = ?1 AND state = 'done'",
                row -> row.integer(0),
                bob)
            .orElseThrow());
  }
}
