/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.engine.ChatWire;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * What the server puts in a person's inbox as threads change and what takes it out: an agent's ask,
 * a mention, a task's review and wait, and the loss of the thread, each told to that person alone
 * with their count of open items.
 */
class InboxItemsTest extends InboxWorld {

  private static final Map<String, Object> PERMISSION =
      Map.of("type", "permission", "words", "Run echo hi", "always", List.of());
  private static final Map<String, Object> QUESTION =
      Map.of("type", "question", "questions", List.of());

  private static final ChatWire.Reply ALLOW =
      new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of());

  @Test
  void anAgentsLeaveToActIsAnApprovalForTheOwnerWithItsDecisionsAndAQuestionIsAnAsk() {
    var thread = agentThread("t-ask");
    var session = turnOf(thread, "s-ask");
    told.clear();

    var permission =
        turns
            .asks()
            .asked(session, "r1", "Run echo hi", List.of("allow", "deny"), PERMISSION, AT)
            .orElseThrow();
    var question =
        turns
            .asks()
            .asked(session, "r2", "Which branch?", List.of("answer"), QUESTION, AT)
            .orElseThrow();

    var items = items(ada);
    assertEquals(2, items.size());
    var approval = itemAbout(items, permission.id());
    assertEquals(InboxItem.Kind.APPROVAL, approval.kind());
    assertEquals("Run echo hi", approval.text());
    assertEquals(List.of("allow", "deny"), approval.options());
    assertEquals(thread.id(), approval.threadId());
    assertEquals(channelId, approval.channelId());
    assertEquals(AT, approval.at());
    assertTrue(approval.open());
    var asked = itemAbout(items, question.id());
    assertEquals(InboxItem.Kind.ASK, asked.kind());
    assertEquals(List.of(), asked.options());
    assertEquals(2L, channels.me(ada).value().inboxOpen());
    assertEquals(
        List.of(StreamLog.EventType.INBOX_ADDED, StreamLog.EventType.INBOX_ADDED), told.types(ada));
    var wire = InboxHeard.object(told.inbox(ada).getFirst());
    assertEquals(
        Map.ofEntries(
            Map.entry("id", approval.id()),
            Map.entry("kind", "approval"),
            Map.entry("thread_id", thread.id()),
            Map.entry("channel_id", channelId),
            Map.entry("thread_title", "Work"),
            Map.entry("unread", true),
            Map.entry("message", permission.id().format()),
            Map.entry("by", "claude-code"),
            Map.entry("summary", "Run echo hi"),
            Map.entry("text", "Run echo hi"),
            Map.entry("options", List.of("allow", "deny")),
            Map.entry("at", DateTimeUtils.format(AT)),
            Map.entry("state", "open"),
            Map.entry("inbox_open", 1),
            Map.entry("inbox_needs_you", 1)),
        wire);
    assertEquals(2, InboxHeard.object(told.inbox(ada).getLast()).get("inbox_open"));
    assertTrue(told.inbox(bob).isEmpty() && told.inbox(carol).isEmpty());
  }

  @Test
  void anAsksQuestionIsClippedToAPreviewInTheInbox() {
    var thread = agentThread("t-long");
    var session = turnOf(thread, "s-long");
    var plan = "p".repeat(MessagingLimits.THREAD_PREVIEW_MAX + 50);

    turns
        .asks()
        .asked(session, "r1", plan, List.of("allow", "deny"), Map.of("type", "plan"), AT)
        .orElseThrow();

    var item = items(ada).getFirst();
    assertEquals(InboxItem.Kind.APPROVAL, item.kind());
    assertEquals(MessagingLimits.preview(plan), item.text());
  }

  @Test
  void anAskIsAnApprovalOrAQuestionByTheDecisionsItOffersWhateverItsRequestSays() {
    var thread = agentThread("t-kinds");
    var session = turnOf(thread, "s-kinds");

    var untyped =
        turns
            .asks()
            .asked(session, "r1", "Go?", List.of("allow", "deny"), Map.of(), AT)
            .orElseThrow();
    var answered =
        turns
            .asks()
            .asked(session, "r2", "Which?", List.of("answer"), Map.of("type", "permission"), AT)
            .orElseThrow();

    var items = items(ada);
    assertEquals(InboxItem.Kind.APPROVAL, itemAbout(items, untyped.id()).kind());
    assertEquals(InboxItem.Kind.ASK, itemAbout(items, answered.id()).kind());
  }

  @Test
  void anAskAnsweredOrWithdrawnByAnyPathLeavesTheInbox() {
    var asks = turns.asks();
    var sentence = AskStore.withdrawnSentence("claude-code");

    var answeredThread = agentThread("t-answered");
    var answered = askIn(answeredThread, "s-answered", "r1");
    asks.answered(ada, answeredThread.id(), answered.seq(), "c1", ALLOW, AT);
    assertGone(answered);

    var withdrawnThread = agentThread("t-withdrawn");
    var withdrawn = askIn(withdrawnThread, "s-withdrawn", "r1");
    asks.withdrawn("s-withdrawn", "r1", sentence, AT);
    assertGone(withdrawn);

    var againThread = agentThread("t-again");
    var first = askIn(againThread, "s-again", "r1");
    var second =
        asks.asked("s-again", "r1", "Again?", List.of("allow"), PERMISSION, AT).orElseThrow();
    assertGone(first);
    assertEquals(second.id(), items(ada).getFirst().message());
    asks.withdrawOpen(againThread.id(), 1L, sentence, AT);
    assertGone(second);

    var endedThread = agentThread("t-ended");
    var ended = askIn(endedThread, "s-ended", "r1");
    turns.closed("s-ended", 1L, null, AT, null);
    assertGone(ended);

    var undoneThread = agentThread("t-undone");
    var undone = askIn(undoneThread, "s-undone", "r1");
    turns.unclaim(undoneThread.id(), 1L);
    assertGone(undone);

    var orphanThread = agentThread("t-orphan");
    var orphan = askIn(orphanThread, "s-orphan", "r1");
    turns.opened("s-orphan", 1L, AT);
    var afterRestart = new TurnStore(db, log);
    afterRestart.abandon(orphanThread.id(), 1L, AT);
    assertGone(orphan);

    assertEquals(0L, channels.me(ada).value().inboxOpen());
    assertTrue(
        told.inbox(ada).stream()
            .filter(each -> each.event().type() == StreamLog.EventType.INBOX_REMOVED)
            .allMatch(
                each -> Integer.valueOf(0).equals(InboxHeard.object(each).get("inbox_open"))));
  }

  @Test
  void anAgentsAskIsNeverMarkedDoneButSnoozedUntilItIsAnsweredInItsThread() {
    var thread = agentThread("t-done-ask");
    var approval = askIn(thread, "s-done-ask", "r1");
    turns.asks().asked("s-done-ask", "r2", "Which branch?", List.of("answer"), QUESTION, AT);
    var held = items(ada);
    told.clear();

    for (var item : held) {
      var refusal =
          assertThrows(MessagingConflictException.class, () -> inbox.done(ada, item.id()));
      assertEquals("Answer this in the thread, or snooze it.", refusal.getMessage());
    }

    assertEquals(
        List.of(InboxItem.Kind.ASK, InboxItem.Kind.APPROVAL),
        held.stream().map(InboxItem::kind).toList());
    assertEquals(held, items(ada));
    assertEquals(List.of(), told.inbox(ada), "a refused done tells nothing");
    var snoozed = itemAbout(held, approval.id());
    assertEquals(
        new InboxItem.NextReply(),
        inbox.snooze(ada, snoozed.id(), new InboxItem.NextReply()).value().item().snoozed());
    turns.asks().answered(ada, thread.id(), approval.seq(), "c1", ALLOW, AT);
    assertGone(approval);
  }

  @Test
  void aSnoozeToTheNextReplyEndsWithAPersonsOrAnAgentsMessageAndNeverWithANote() {
    var thread = agentThread("t-wake");
    mention(thread, "m1", "Bob, when you can.", bob);
    tasks.put(ada, thread.id(), change(null, null, null));
    inbox.snooze(bob, items(bob).getFirst().id(), new InboxItem.NextReply());
    told.clear();

    messages.note(thread.id(), "claude-code", "Ada has no workspace in app.").orElseThrow();
    tasks.claim(ada, thread.id(), "cl-1", false, TaskStore.Claimer.AGENT);
    clock.set(AT.plus(MessagingLimits.TASK_CLAIM_LAPSE));
    assertEquals(1, tasks.lapse());

    assertEquals(
        new InboxItem.NextReply(),
        items(bob).getFirst().snoozed(),
        "the harness's note and Sail's own are no reply");
    assertEquals(List.of(), told.inbox(bob));

    askIn(thread, "s-wake", "r1");

    assertTrue(items(bob).getFirst().open(), "an agent's message is a reply");
    assertEquals(List.of(StreamLog.EventType.INBOX_CHANGED), told.types(bob));
  }

  @Test
  void aMentionIsAnItemForEachPersonMentionedButTheAuthorAndAnAgent() {
    var thread = plainThread("t-mention", ThreadStore.Visibility.CHANNEL);
    told.clear();

    var posted =
        messages
            .postMessage(
                ada,
                thread.id(),
                "m1",
                "Bob and Carol, look.",
                ThreadMessages.ReplyWhen.NOW,
                List.of(bob, ada, carol, "antigravity"))
            .value();

    var bobs = items(bob);
    assertEquals(1, bobs.size());
    var mention = bobs.getFirst();
    assertEquals(InboxItem.Kind.MENTION, mention.kind());
    assertEquals("Bob and Carol, look.", mention.text());
    assertEquals(posted.id(), mention.message());
    assertEquals(List.of(), mention.options());
    assertEquals(1, items(carol).size());
    assertEquals(List.of(), items(ada));
    assertEquals(List.of(StreamLog.EventType.INBOX_ADDED), told.types(bob));
    assertEquals(List.of(StreamLog.EventType.INBOX_ADDED), told.types(carol));
    assertEquals(List.of(), told.types(ada));
    assertEquals(
        List.of(),
        db.query(
            "SELECT person_id FROM inbox_items WHERE person_id = 'antigravity'",
            row -> row.text(0)));
  }

  @Test
  void aMentionInANewThreadIsAnItemAndALongOneIsClipped() {
    var text = "x".repeat(MessagingLimits.THREAD_PREVIEW_MAX + 10);

    threads.createThread(
        ada, channelId, "t-first", "First", text, ThreadStore.Visibility.CHANNEL, List.of(bob));

    assertEquals(MessagingLimits.preview(text), items(bob).getFirst().text());
  }

  @Test
  void aLaterMentionInTheSameThreadReplacesTheEarlierAndOpensIt() {
    var thread = plainThread("t-again", ThreadStore.Visibility.CHANNEL);
    mention(thread, "m1", "First.", bob);
    var first = items(bob).getFirst();
    inbox.snooze(bob, first.id(), new InboxItem.Until(AT.plus(Duration.ofHours(1))));
    clock.set(AT.plusSeconds(5));
    told.clear();

    var second = mention(thread, "m2", "Second.", bob);

    var items = items(bob);
    assertEquals(1, items.size());
    var replaced = items.getFirst();
    assertEquals(first.id(), replaced.id());
    assertEquals("Second.", replaced.text());
    assertEquals(second.id(), replaced.message());
    assertEquals(second.at(), replaced.at());
    assertTrue(replaced.open());
    assertEquals(List.of(StreamLog.EventType.INBOX_CHANGED), told.types(bob));
    assertEquals(1, InboxHeard.object(told.inbox(bob).getFirst()).get("inbox_open"));
  }

  @Test
  void aMentionInARestrictedThreadReachesOnlyThoseWhoSeeIt() {
    var secret = plainThread("t-secret", ThreadStore.Visibility.RESTRICTED);
    threads.addParticipant(ada, secret.id(), bob);

    mention(secret, "m1", "Both of you.", bob, carol);

    assertEquals(1, items(bob).size());
    assertEquals(List.of(), items(carol));
    assertEquals(List.of(), told.types(carol));
  }

  @Test
  void readingTheThreadToTheMentionOrPostingInItOrReadingTheChannelTakesTheMentionOut() {
    var read = plainThread("t-read", ThreadStore.Visibility.CHANNEL);
    var mentioned = mention(read, "m1", "Read me.", bob);
    messages.postMessage(ada, read.id(), "m2", "More.", ThreadMessages.ReplyWhen.NOW, List.of());
    channels.readThread(bob, read.id(), mentioned.seq() - 1L);
    assertEquals(1, items(bob).size());
    told.clear();
    channels.readThread(bob, read.id(), mentioned.seq());
    assertEquals(List.of(), items(bob));
    assertEquals(List.of(StreamLog.EventType.INBOX_REMOVED), told.types(bob));
    assertEquals(
        StreamLog.Audience.person(channelId, read.id(), bob),
        told.inbox(bob).getFirst().audience());

    var replied = plainThread("t-replied", ThreadStore.Visibility.CHANNEL);
    mention(replied, "m1", "Reply to me.", bob);
    messages.postMessage(bob, replied.id(), "b1", "Done.", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(List.of(), items(bob));

    var answered = agentThread("t-answered");
    messages.postMessage(
        bob, answered.id(), "m-ans", "Answer it, Ada.", ThreadMessages.ReplyWhen.NOW, List.of(ada));
    var ask = askIn(answered, "s-answered", "r1");
    turns.asks().answered(ada, answered.id(), ask.seq(), "c1", ALLOW, AT);
    assertEquals(List.of(), items(ada), "an answer reads the thread as a post does");

    var channelRead = plainThread("t-channel", ThreadStore.Visibility.CHANNEL);
    mention(channelRead, "m1", "Read the channel.", bob);
    var later = plainThread("t-later", ThreadStore.Visibility.CHANNEL);
    var upTo = log.position();
    mention(later, "m1", "After the read.", bob);
    channels.readChannel(bob, channelId, upTo);
    assertEquals(List.of(later.id()), items(bob).stream().map(InboxItem::threadId).toList());
  }

  @Test
  void aTaskInReviewIsAReviewForItsAccountablePersonUnlessTheyMovedIt() {
    var thread = plainThread("t-review", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, thread.id(), change(null, null, null));
    tasks.claim(bob, thread.id(), "cl-1", false, TaskStore.Claimer.PERSON);
    told.clear();

    tasks.put(bob, thread.id(), change(Task.Stage.IN_REVIEW, null, null));

    var review = items(ada).getFirst();
    assertEquals(InboxItem.Kind.REVIEW, review.kind());
    assertEquals("Ready for your review: Work", review.text());
    assertEquals(null, review.message());
    assertEquals(List.of(StreamLog.EventType.INBOX_ADDED), told.types(ada));
    assertEquals(List.of(), told.types(bob));

    tasks.put(ada, thread.id(), change(null, carol, null));
    assertEquals(List.of(), items(ada));
    assertEquals(InboxItem.Kind.REVIEW, items(carol).getFirst().kind());

    tasks.put(carol, thread.id(), change(Task.Stage.READY, null, null));
    assertEquals(List.of(), items(carol));

    tasks.claim(carol, thread.id(), "cl-2", false, TaskStore.Claimer.PERSON);
    tasks.put(carol, thread.id(), change(Task.Stage.IN_REVIEW, null, null));
    assertEquals(List.of(), items(carol), "the accountable person moved it there themselves");

    tasks.put(carol, thread.id(), change(null, bob, null));
    assertEquals(InboxItem.Kind.REVIEW, items(bob).getFirst().kind());
    tasks.put(
        bob,
        thread.id(),
        new TaskStore.Change(null, null, null, null, new Task.Limit(100L, 60L), null));
    assertEquals(1, items(bob).size(), "a change that keeps the review keeps its item");

    tasks.remove(bob, thread.id());
    assertEquals(List.of(), items(bob));
  }

  @Test
  void aReviewHandedToTheOneWhoHandsItIsNotTheirsToBeToldOf() {
    var thread = plainThread("t-handed", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, thread.id(), change(null, null, null));
    tasks.claim(bob, thread.id(), "cl-1", false, TaskStore.Claimer.PERSON);
    tasks.put(bob, thread.id(), change(Task.Stage.IN_REVIEW, null, null));
    var later = plainThread("t-later", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, later.id(), change(null, null, null));
    tasks.claim(bob, later.id(), "cl-later", false, TaskStore.Claimer.PERSON);
    channels.removeMember(ada, channelId, ada);
    assertEquals(List.of(), items(ada));
    tasks.put(bob, later.id(), change(Task.Stage.IN_REVIEW, null, null));
    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM inbox_items WHERE person_id = ?1", r -> r.integer(0), ada)
            .orElseThrow(),
        "no item is made for an accountable person who no longer sees the thread");

    tasks.put(carol, thread.id(), change(null, carol, null));

    assertEquals(List.of(), items(carol));
    var untitled =
        threads
            .createThread(
                carol,
                channelId,
                "t-untitled",
                null,
                "go",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    ThreadRename.rename(threads, carol, untitled.id(), null);
    tasks.put(carol, untitled.id(), change(null, bob, null));
    tasks.claim(carol, untitled.id(), "cl-2", false, TaskStore.Claimer.PERSON);
    tasks.put(carol, untitled.id(), change(Task.Stage.IN_REVIEW, null, null));
    assertEquals(
        List.of("A task is ready for your review."),
        items(bob).stream().map(InboxItem::text).toList());
  }

  @Test
  void aTaskThatWaitsOnAPersonIsAWaitInTheirInboxUntilItWaitsOnNobody() {
    var thread = plainThread("t-needs", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, thread.id(), change(null, null, bob));

    var waits = items(bob).getFirst();
    assertEquals(InboxItem.Kind.WAITS, waits.kind());
    assertEquals("Waits on you: Work", waits.text());

    tasks.put(ada, thread.id(), change(null, null, carol));
    assertEquals(List.of(), items(bob));
    assertEquals(1, items(carol).size());

    tasks.put(ada, thread.id(), change(Task.Stage.DONE, null, null));
    assertEquals(List.of(), items(carol), "a done task waits on nobody");

    tasks.put(ada, thread.id(), change(Task.Stage.READY, null, null));
    tasks.claim(bob, thread.id(), "cl-1", false, TaskStore.Claimer.PERSON);
    tasks.put(bob, thread.id(), change(null, null, bob));
    assertEquals(List.of(), items(bob), "who says the task waits on them is not told so");
    tasks.put(bob, thread.id(), change(null, null, carol));
    tasks.put(bob, thread.id(), change(null, null, MessagingLimits.TASK_NEEDS_NOBODY));
    assertEquals(List.of(), items(carol));

    var untitled =
        threads
            .createThread(
                ada, channelId, "t-untitled", null, "go", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    ThreadRename.rename(threads, ada, untitled.id(), null);
    tasks.put(ada, untitled.id(), change(null, null, carol));
    assertEquals("A task waits on you.", items(carol).getFirst().text());
    tasks.remove(ada, untitled.id());
    assertEquals(List.of(), items(carol));
  }

  @Test
  void anItemGoesTheMomentItsPersonCanNoLongerSeeItsThreadAndIsToldAfterTheThreadGoes() {
    var secret = plainThread("t-secret", ThreadStore.Visibility.RESTRICTED);
    threads.addParticipant(ada, secret.id(), bob);
    mention(secret, "m1", "Secret.", bob);
    var open = plainThread("t-open", ThreadStore.Visibility.CHANNEL);
    mention(open, "m1", "Open.", bob);
    told.clear();

    threads.removeParticipant(ada, secret.id(), bob);

    assertEquals(List.of(open.id()), items(bob).stream().map(InboxItem::threadId).toList());
    var bobs = told.toPerson(bob);
    assertEquals(
        List.of(
            StreamLog.EventType.THREAD_REMOVED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.COUNTS_CHANGED),
        bobs.stream().map(each -> each.event().type()).toList());
    assertEquals(1, InboxHeard.object(bobs.get(1)).get("inbox_open"));
    told.clear();

    channels.removeMember(ada, channelId, bob);

    assertEquals(List.of(), items(bob));
    assertEquals(0L, channels.me(bob).value().inboxOpen());
    var left = told.toPerson(bob);
    assertEquals(
        List.of(
            StreamLog.EventType.CHANNEL_REMOVED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.COUNTS_CHANGED),
        left.stream().map(each -> each.event().type()).toList());
    assertEquals(StreamLog.Audience.person(channelId, open.id(), bob), left.get(1).audience());
    assertEquals(StreamLog.Audience.personOnly(bob), left.get(2).audience());

    mention(open, "m2", "Carol too.", carol);
    new FdeStore(db).remove(carol);
    assertEquals(0L, count("SELECT COUNT(*) FROM inbox_items"));
  }

  private ThreadStore.Thread agentThread(String clientId) {
    return threads
        .createThread(
            ada,
            channelId,
            clientId,
            "Work",
            "start",
            ThreadStore.Visibility.CHANNEL,
            List.of("claude-code"))
        .value();
  }

  /** Opens a turn of Claude Code in {@code thread} under chat {@code session}, Ada's. */
  private String turnOf(ThreadStore.Thread thread, String session) {
    new ChatStore(db)
        .open(
            new ChatStore.Chat(
                session,
                ada,
                "app",
                "main",
                "claude-code",
                "default",
                false,
                null,
                false,
                false,
                0,
                AT,
                null,
                thread.id()));
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    return session;
  }

  /** An open turn's permission ask of Ada in {@code thread}, which her inbox holds. */
  private ThreadMessages.Message askIn(ThreadStore.Thread thread, String session, String request) {
    turnOf(thread, session);
    var ask =
        turns
            .asks()
            .asked(session, request, "Run?", List.of("allow", "deny"), PERMISSION, AT)
            .orElseThrow();
    assertEquals(ask.id(), itemAbout(items(ada), ask.id()).message());
    return ask;
  }

  @Test
  void eachEventOfOneChangeCarriesTheCountAsThatEventLeavesIt() {
    for (var i = 0; i < 3; i++) {
      mention(plainThread("t-read-" + i, ThreadStore.Visibility.CHANNEL), "m", "Look.", bob);
    }
    told.clear();

    channels.readChannel(bob, channelId, log.position());

    assertEquals(List.of(2, 1, 0), counts(bob));

    for (var i = 0; i < 3; i++) {
      mention(plainThread("t-lost-" + i, ThreadStore.Visibility.CHANNEL), "m", "Look.", bob);
    }
    var snoozed = items(bob).getLast();
    inbox.snooze(bob, snoozed.id(), new InboxItem.NextReply());
    told.clear();

    channels.removeMember(ada, channelId, bob);

    var open = 2;
    var expected = new ArrayList<Object>();
    for (var each : told.inbox(bob)) {
      open -= snoozed.id().equals(InboxHeard.object(each).get("id")) ? 0 : 1;
      expected.add(open);
    }
    assertEquals(3, expected.size());
    assertEquals(expected, counts(bob), "a snoozed item gone leaves the count as it was");
    assertEquals(0, expected.getLast());
  }

  @Test
  void anItemGoneWhileSnoozedLeavesTheCountAsItWas() {
    var read = plainThread("t-read", ThreadStore.Visibility.CHANNEL);
    var secret = plainThread("t-secret", ThreadStore.Visibility.RESTRICTED);
    threads.addParticipant(ada, secret.id(), bob);
    var channelRead = plainThread("t-channel", ThreadStore.Visibility.CHANNEL);
    var open = plainThread("t-open", ThreadStore.Visibility.CHANNEL);
    var readMention = mention(read, "m", "Read.", bob);
    mention(secret, "m", "Secret.", bob);
    mention(channelRead, "m", "Channel.", bob);
    for (var item : items(bob)) {
      inbox.snooze(bob, item.id(), new InboxItem.NextReply());
    }
    var openMention = mention(open, "m", "Open.", bob);
    var openItem = itemAbout(items(bob), openMention.id()).id();
    told.clear();

    channels.readThread(bob, read.id(), readMention.seq());
    threads.removeParticipant(ada, secret.id(), bob);
    channels.readChannel(bob, channelId, log.position());

    var expected = new ArrayList<Object>();
    var left = 1;
    for (var each : told.inbox(bob)) {
      left -= openItem.equals(InboxHeard.object(each).get("id")) ? 1 : 0;
      expected.add(left);
    }
    assertEquals(4, expected.size());
    assertEquals(expected, counts(bob), "only the open mention took one away");

    var asked = agentThread("t-asked");
    var ask = askIn(asked, "s-asked", "r1");
    inbox.snooze(ada, itemAbout(items(ada), ask.id()).id(), new InboxItem.NextReply());
    told.clear();
    turns.asks().withdrawOpen(asked.id(), 1L, AskStore.withdrawnSentence("claude-code"), AT);
    assertEquals(List.of(0), counts(ada));
  }

  @Test
  void anAskOfAnOwnerWhoNoLongerActsInTheThreadIsInNoInbox() {
    var thread = agentThread("t-gone");
    var session = turnOf(thread, "s-gone");
    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?1", ada);

    turns
        .asks()
        .asked(session, "r1", "Run?", List.of("allow", "deny"), PERMISSION, AT)
        .orElseThrow();

    assertEquals(
        0L, db.queryOne("SELECT COUNT(*) FROM inbox_items", row -> row.integer(0)).orElseThrow());
    assertEquals(List.of(), told.inbox(ada));
  }

  @Test
  void theInboxFirstStoredHoldsWhatTheRulesOfNowWouldHaveMade() {
    var asked = agentThread("t-asked");
    var session = turnOf(asked, "s-asked");
    var question = "Run \uD83D\uDE42 " + "x".repeat(MessagingLimits.THREAD_PREVIEW_MAX);
    turns.asks().asked(session, "r1", question, List.of("allow", "deny"), PERMISSION, AT);
    turns.asks().asked(session, "r2", "Which branch?", List.of("answer"), QUESTION, AT);
    var reviewed = plainThread("t-reviewed", ThreadStore.Visibility.CHANNEL);
    tasks.put(ada, reviewed.id(), change(null, null, carol));
    tasks.claim(bob, reviewed.id(), "cl-1", false, TaskStore.Claimer.PERSON);
    tasks.put(bob, reviewed.id(), change(Task.Stage.IN_REVIEW, null, null));
    var untitled =
        threads
            .createThread(
                ada, channelId, "t-untitled", null, "go", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    ThreadRename.rename(threads, ada, untitled.id(), null);
    tasks.put(ada, untitled.id(), change(null, null, bob));
    var made = stored();
    assertEquals(5, made.size(), String.join("\n", made));

    db.transaction(
        () -> {
          db.execute("DELETE FROM inbox_items");
          InboxItems.BACKFILL.forEach(db::execute);
        });

    assertEquals(made, stored());
    for (var item : items(ada)) {
      assertEquals(item.id(), MessagingLimits.requireInboxItemId(item.id()));
    }
  }

  private void assertGone(ThreadMessages.Message ask) {
    assertTrue(
        items(ada).stream().noneMatch(item -> ask.id().equals(item.message())),
        "the item of ask " + ask.id().format() + " is gone");
  }

  private List<Object> counts(String personId) {
    return told.inbox(personId).stream()
        .map(each -> InboxHeard.object(each).get("inbox_open"))
        .toList();
  }

  /** Every stored item as its row says it, all but its id. */
  private List<String> stored() {
    return db.query(
        "SELECT person_id || '|' || thread_id || '|' || cause || '|' || ask_seq || '|' || kind"
            + " || '|' || COALESCE(message_seq, '') || '|' || text || '|' || COALESCE(options, '')"
            + " || '|' || at || '|' || open"
            + " FROM inbox_items ORDER BY person_id, thread_id, cause, ask_seq",
        row -> row.text(0));
  }

  private long count(String sql) {
    return db.queryOne(sql, row -> row.integer(0)).orElseThrow();
  }
}
