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
import java.util.Map;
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
  void doneTakesTheItemOutOnceAndAgainFindsNothing() {
    var thread = plainThread("t-done", ThreadStore.Visibility.CHANNEL);
    mention(thread, "m1", "Done with.", bob);
    var item = items(bob).getFirst();
    told.clear();

    var done = inbox.done(bob, item.id());

    assertEquals(new InboxStore.Done(item.id(), 0L), done.value());
    assertEquals(log.position(), done.seq());
    assertEquals(List.of(StreamLog.EventType.INBOX_REMOVED), told.types(bob));
    assertEquals(
        Map.of("id", item.id(), "inbox_open", 0), InboxHeard.object(told.inbox(bob).getFirst()));
    assertEquals(
        StreamLog.Audience.person(channelId, thread.id(), bob),
        told.inbox(bob).getFirst().audience());
    assertThrows(MessagingNotFoundException.class, () -> inbox.done(bob, item.id()));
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
        StreamLog.EventType.INBOX_REMOVED,
        told.inbox(bob).getLast().event().type(),
        "the done is the last thing Bob is told");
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
}
