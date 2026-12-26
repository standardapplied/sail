/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.identity.Acting;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import java.util.stream.LongStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

class MessagingCeilingsTest {

  /**
   * What an inbox item made or gone for one person costs the write that makes or ends it: the
   * item's insert or delete, the person's count of open items, and the event that tells them.
   */
  static final long INBOX_TOLD_STATEMENTS = 3L;

  static final long POST_MESSAGE_STATEMENTS = 14L;

  /**
   * What a post adds when its author had not read the thread to its end: the thread as they now see
   * it, their channel's flag, the {@code thread.read} that tells their other devices, and the
   * personal {@code counts.changed} updating {@code unread_threads}.
   */
  static final long POST_READING_MORE_STATEMENTS = 6L;

  static final long CREATE_THREAD_STATEMENTS = 14L;
  static final long ADD_RESTRICTED_PARTICIPANT_STATEMENTS = 16L;
  static final long ADD_PARTICIPANT_STATEMENTS = 8L;
  static final long POST_MENTION_MEMBERS_STATEMENTS = 21L;
  static final long POST_AGENT_JOIN_STATEMENTS = 22L;
  static final long POST_AGENT_PRESENT_STATEMENTS = 17L;
  static final long ADD_AGENT_STATEMENTS = 12L;
  static final long REMOVE_AGENT_STATEMENTS = 10L;
  static final long SET_DIRECT_STATEMENTS = 8L;
  static final long MAY_DIRECT_STATEMENTS = 3L;
  static final long WHO_READS_STATEMENTS = 3L;
  static final long THREAD_STATEMENTS = 4L;
  static final long THREADS_PAGE_STATEMENTS = 5L;
  static final long MESSAGES_PAGE_STATEMENTS = 5L;
  static final long ME_STATEMENTS = 6L;
  static final long READ_THREAD_STATEMENTS = 12L;
  static final long READ_CHANNEL_STATEMENTS = 13L;
  static final long REMOVE_PERSON_STATEMENTS = 8L;

  /**
   * What emitting one personal {@code counts.changed} event costs: one indexed read of the person's
   * {@code (running, tasks_open)} counts and one {@code stream_events} insert.
   */
  static final long COUNTS_CHANGED_STATEMENTS = 2L;

  static final long TURN_WAITING_STATEMENTS = 5L;
  static final long TURN_CLAIM_STATEMENTS = 12L + COUNTS_CHANGED_STATEMENTS;
  static final long TURN_OPENED_STATEMENTS = 4L;
  static final long TURN_CLOSED_TEXT_AND_STEPS_STATEMENTS = 23L + COUNTS_CHANGED_STATEMENTS;
  static final long TURN_UNOWNED_STATEMENTS = 4L;
  static final long TURN_STEPS_OF_STATEMENTS = 5L;

  /**
   * What flipping a person's {@code channel.needs_you} costs: snapshot before, load channel after,
   * and append personal {@code channel.changed}.
   */
  static final long CHANNEL_NEEDS_YOU_FLIP_STATEMENTS = 3L;

  /**
   * An ask opening, answered and withdrawn while its turn goes on each end with the thread's {@code
   * thread.changed} (plus maintaining {@code threads.open_ask_to} and emitting personal {@code
   * channel.changed} when {@code channel.needs_you} flips).
   */
  static final long ASK_ASKED_STATEMENTS =
      15L
          + INBOX_TOLD_STATEMENTS
          + CHANNEL_NEEDS_YOU_FLIP_STATEMENTS
          + 1L
          + COUNTS_CHANGED_STATEMENTS;

  static final long ASK_WITHDRAWN_STATEMENTS =
      12L + INBOX_TOLD_STATEMENTS + CHANNEL_NEEDS_YOU_FLIP_STATEMENTS;
  static final long ASK_WITHDRAW_OPEN_STATEMENTS =
      8L + INBOX_TOLD_STATEMENTS + CHANNEL_NEEDS_YOU_FLIP_STATEMENTS;
  static final long ASK_READ_STATEMENTS = 4L;
  static final long ASK_ANSWERED_STATEMENTS =
      27L
          + INBOX_TOLD_STATEMENTS
          + CHANNEL_NEEDS_YOU_FLIP_STATEMENTS
          + 1L
          + COUNTS_CHANGED_STATEMENTS;
  static final long TASK_PUT_ON_BOARD_STATEMENTS = 7L + COUNTS_CHANGED_STATEMENTS;
  static final long TASK_CHANGE_STATEMENTS = 8L;
  static final long TASK_CLAIM_STATEMENTS = 7L;
  static final long TASK_RENEW_STATEMENTS = 6L;
  static final long TASK_RELEASE_STATEMENTS = 8L;

  /**
   * Taking a task off the board: one more read lists the done or dropped tasks that wait for it,
   * each of which then takes three more (its thread read, its people lookup, and its {@code
   * task.changed}).
   */
  static final long TASK_REMOVE_STATEMENTS = 8L + COUNTS_CHANGED_STATEMENTS;

  static final long TASK_LAPSE_ONE_STATEMENTS = 10L + 1L + COUNTS_CHANGED_STATEMENTS;
  static final long BOARD_PAGE_STATEMENTS = 5L;
  static final long INBOX_PAGE_STATEMENTS = 5L;
  static final long INBOX_SNOOZE_STATEMENTS = 7L;
  static final long INBOX_SNOOZE_AS_IT_IS_STATEMENTS = 5L;
  static final long INBOX_DONE_STATEMENTS = 9L;
  static final long INBOX_REOPEN_STATEMENTS = 8L;
  static final long INBOX_WAKE_ONE_STATEMENTS = 6L;

  private Sqlite db;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private ThreadAgents threadAgents;
  private String ada;
  private String bob;
  private String carol;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
    threadAgents = new ThreadAgents(db, log);
    ada = fdes.add("ada", "Ada", null, "member").id();
    bob = fdes.add("bob", "Bob", null, "member").id();
    carol = fdes.add("carol", "Carol", null, "member").id();
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void postMessageTakesAFixedNumberOfStatementsRegardlessOfHistoryAndNeverScans() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    var thread =
        threads
            .createThread(
                ada, channel.id(), "t1", "Load", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();

    var eventsBeforeSmall = eventCount();
    var beforeSmall = db.statements();
    threadMessages.postMessage(
        ada, thread.id(), "m-small", "hello", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(POST_MESSAGE_STATEMENTS, db.statements() - beforeSmall);
    assertEquals(eventsBeforeSmall + 1, eventCount());
    assertFalse(db.inScope());

    db.transaction(
        () -> {
          for (var seq = 3L; seq <= 5_000L; seq++) {
            db.execute(
                ThreadMessages.INSERT_MESSAGE_SQL,
                thread.id(),
                seq,
                ada,
                ThreadMessages.MessageKind.TEXT.wire(),
                "bulk " + seq,
                null,
                null,
                Instant.ofEpochMilli(seq),
                seq,
                null,
                null,
                null,
                null,
                null,
                null);
          }
          db.execute(
              ThreadStore.UPDATE_THREAD_LAST_SQL,
              5_000L,
              ada,
              "bulk 5000",
              Instant.ofEpochMilli(5_000L),
              5_000L,
              thread.id());
        });

    var eventsBeforeLarge = eventCount();
    var beforeLarge = db.statements();
    var posted =
        threadMessages
            .postMessage(
                ada, thread.id(), "m-large", "after 5000", ThreadMessages.ReplyWhen.NOW, List.of())
            .value();
    assertEquals(
        POST_MESSAGE_STATEMENTS + POST_READING_MORE_STATEMENTS,
        db.statements() - beforeLarge,
        "ada had read 2 of the 5,000: her post reads the rest and tells her other devices");
    assertEquals(5_001L, posted.seq());
    assertEquals(eventsBeforeLarge + 3, eventCount());

    var beforeRead = db.statements();
    threadMessages.postMessage(
        ada, thread.id(), "m-read", "after 5001", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(POST_MESSAGE_STATEMENTS, db.statements() - beforeRead);
    assertEquals(eventsBeforeLarge + 4, eventCount(), "read to the end: no thread.read");

    var restricted =
        threads
            .createThread(
                ada,
                channel.id(),
                "t-restricted",
                "Secret",
                "first",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    var beforeRestricted = db.statements();
    threadMessages.postMessage(
        ada, restricted.id(), "m-r", "second", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(
        POST_MESSAGE_STATEMENTS,
        db.statements() - beforeRestricted,
        "posting to a restricted thread reads its participants in the same statement");

    var accessPlan = explain(MessagingAccess.THREAD_ACCESS_SQL, thread.id(), ada);
    assertFalse(accessPlan.contains("SCAN"), accessPlan);

    var probePlan =
        explain(ThreadMessages.FIND_MESSAGE_BY_CLIENT_ID_SQL, thread.id(), ada, "m-large");
    assertFalse(probePlan.contains("SCAN"), probePlan);
    assertTrue(probePlan.contains("idx_messages_thread_client"), probePlan);

    var updateThreadPlan =
        explain(
            ThreadStore.UPDATE_THREAD_LAST_SQL,
            5_002L,
            ada,
            "p",
            Instant.ofEpochMilli(1L),
            5_002L,
            thread.id());
    assertFalse(updateThreadPlan.contains("SCAN"), updateThreadPlan);

    var advancePlan = explain(ThreadStore.ADVANCE_UNREAD_ABOVE_SQL, channel.id(), ada, 5_002L);
    assertFalse(advancePlan.contains("SCAN"), advancePlan);
    assertFalse(advancePlan.contains("USE TEMP B-TREE"), advancePlan);
  }

  @Test
  void postMessageRollsBackStreamEventAndThreadUpdateWhenMessageInsertFails() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    var thread =
        threads
            .createThread(
                ada,
                channel.id(),
                "t1",
                "Atomic",
                "opening",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    var eventsBefore = eventCount();
    var messagesBefore = messageCount(thread.id());
    var beforeRow = threadSnapshot(thread.id());

    db.execute(
        "CREATE TRIGGER fail_message_insert BEFORE INSERT ON messages"
            + " BEGIN SELECT RAISE(ABORT, 'forced insert failure'); END");

    assertThrows(
        SqliteException.class,
        () ->
            threadMessages.postMessage(
                ada,
                thread.id(),
                "m-fail",
                "must roll back",
                ThreadMessages.ReplyWhen.NOW,
                List.of()));

    assertEquals(eventsBefore, eventCount(), "rolled-back post leaves no stream_events row");
    assertEquals(messagesBefore, messageCount(thread.id()));
    assertEquals(beforeRow, threadSnapshot(thread.id()), "rolled-back post leaves thread intact");
  }

  @Test
  void threadsPageAndMessagesPageHaveFixedCountsAndIndexedNoSortPlans() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    var firstThread =
        threads
            .createThread(
                ada,
                channel.id(),
                "t-1",
                "Thread 1",
                "body 1",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();

    var beforeOneThread = db.statements();
    var oneThreadPage = threads.threads(ada, channel.id(), null, 100);
    assertEquals(THREADS_PAGE_STATEMENTS, db.statements() - beforeOneThread);
    assertEquals(1, oneThreadPage.value().threads().size());

    var beforeOneMsg = db.statements();
    var oneMsgPage = threadMessages.messages(ada, firstThread.id(), null, 100);
    assertEquals(MESSAGES_PAGE_STATEMENTS, db.statements() - beforeOneMsg);
    assertEquals(1, oneMsgPage.value().messages().size());

    for (var i = 2; i <= 105; i++) {
      threads.createThread(
          ada,
          channel.id(),
          "t-" + i,
          "Thread " + i,
          "body " + i,
          ThreadStore.Visibility.CHANNEL,
          List.of());
    }
    for (var i = 2; i <= 105; i++) {
      threadMessages.postMessage(
          ada, firstThread.id(), "m-" + i, "msg " + i, ThreadMessages.ReplyWhen.NOW, List.of());
    }

    var before100Threads = db.statements();
    var hundredThreads = threads.threads(ada, channel.id(), null, 100);
    assertEquals(THREADS_PAGE_STATEMENTS, db.statements() - before100Threads);
    assertEquals(100, hundredThreads.value().threads().size());

    var nextToken = hundredThreads.value().nextToken().orElseThrow();
    var beforeNextThreads = db.statements();
    var tailThreads = threads.threads(ada, channel.id(), nextToken, 100);
    assertEquals(THREADS_PAGE_STATEMENTS, db.statements() - beforeNextThreads);
    assertEquals(5, tailThreads.value().threads().size());

    var before100Msgs = db.statements();
    var hundredMsgs = threadMessages.messages(ada, firstThread.id(), null, 100);
    assertEquals(MESSAGES_PAGE_STATEMENTS, db.statements() - before100Msgs);
    assertEquals(100, hundredMsgs.value().messages().size());

    var nextSeq = hundredMsgs.value().messages().getLast().seq();
    var beforeNextMsgs = db.statements();
    var tailMsgs = threadMessages.messages(ada, firstThread.id(), nextSeq, 100);
    assertEquals(MESSAGES_PAGE_STATEMENTS, db.statements() - beforeNextMsgs);
    assertEquals(5, tailMsgs.value().messages().size());

    var threadsFirstPlan = explain(ThreadStore.THREADS_FIRST_PAGE_SQL, channel.id(), ada, 101);
    assertTrue(threadsFirstPlan.contains("idx_threads_channel_activity"), threadsFirstPlan);
    assertFalse(threadsFirstPlan.contains("SCAN"), threadsFirstPlan);
    assertFalse(threadsFirstPlan.contains("USE TEMP B-TREE"), threadsFirstPlan);

    var threadsBeforePlan =
        explain(ThreadStore.THREADS_BEFORE_PAGE_SQL, channel.id(), ada, 50L, 101);
    assertTrue(threadsBeforePlan.contains("idx_threads_channel_activity"), threadsBeforePlan);
    assertFalse(threadsBeforePlan.contains("SCAN"), threadsBeforePlan);
    assertFalse(threadsBeforePlan.contains("USE TEMP B-TREE"), threadsBeforePlan);

    var msgsFirstPlan = explain(ThreadMessages.MESSAGES_FIRST_PAGE_SQL, firstThread.id(), 101);
    assertTrue(msgsFirstPlan.contains("PRIMARY KEY"), msgsFirstPlan);
    assertFalse(msgsFirstPlan.contains("SCAN"), msgsFirstPlan);
    assertFalse(msgsFirstPlan.contains("USE TEMP B-TREE"), msgsFirstPlan);

    var msgsBeforePlan =
        explain(ThreadMessages.MESSAGES_BEFORE_PAGE_SQL, firstThread.id(), 50L, 101);
    assertTrue(msgsBeforePlan.contains("PRIMARY KEY"), msgsBeforePlan);
    assertFalse(msgsBeforePlan.contains("SCAN"), msgsBeforePlan);
    assertFalse(msgsBeforePlan.contains("USE TEMP B-TREE"), msgsBeforePlan);
  }

  @Test
  void singleThreadReadTakesAFixedNumberOfStatementsRegardlessOfHistoryAndNeverScans() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    var thread =
        threads
            .createThread(
                ada,
                channel.id(),
                "t1",
                "Detail",
                "first",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    threadMessages.postMessage(
        ada, thread.id(), "m2", "second", ThreadMessages.ReplyWhen.NOW, List.of());

    var beforeSmall = db.statements();
    var small = threads.thread(ada, thread.id());
    assertEquals(THREAD_STATEMENTS, db.statements() - beforeSmall);
    assertEquals(2L, small.value().last().seq());
    assertEquals(2L, small.value().lastReadSeq());

    bulk(thread.id(), 3L, 5_000L);
    threadMessages.postMessage(
        ada, thread.id(), "m-5001", "latest", ThreadMessages.ReplyWhen.NOW, List.of());

    var beforeLarge = db.statements();
    var large = threads.thread(ada, thread.id());
    assertEquals(THREAD_STATEMENTS, db.statements() - beforeLarge);
    assertEquals(5_001L, large.value().last().seq());
    assertEquals(5_001L, large.value().lastReadSeq());

    var plan = explain(MessagingAccess.THREAD_DETAIL_SQL, thread.id(), ada);
    assertFalse(plan.contains("SCAN"), plan);
    assertFalse(plan.contains("USE TEMP B-TREE"), plan);
  }

  @Test
  void readingAThreadAnswersItsChannelsFlagInTheSameCountOnAThreadOfTwoMessagesAndOf5001() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    channels.addMember(ada, channel.id(), bob);
    var thread =
        threads
            .createThread(
                ada, channel.id(), "t1", "Read", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var other =
        threads
            .createThread(
                ada,
                channel.id(),
                "t2",
                "Other",
                "first",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    threadMessages.postMessage(
        ada, thread.id(), "m2", "second", ThreadMessages.ReplyWhen.NOW, List.of());

    var beforeSmall = db.statements();
    var small = channels.readThread(bob, thread.id(), 2L);
    assertEquals(READ_THREAD_STATEMENTS, db.statements() - beforeSmall);
    assertTrue(small.value().channelUnread(), "the other thread is unread");

    bulk(thread.id(), 3L, 5_000L);
    threadMessages.postMessage(
        ada, thread.id(), "m-5001", "latest", ThreadMessages.ReplyWhen.NOW, List.of());
    channels.readThread(bob, other.id(), 1L);

    var beforeLarge = db.statements();
    var large = channels.readThread(bob, thread.id(), 5_001L);
    assertEquals(READ_THREAD_STATEMENTS, db.statements() - beforeLarge);
    assertFalse(large.value().channelUnread(), "the last unread thread of the channel was read");

    var plan = explain(ChannelStore.CHANNEL_UNREAD_SQL, channel.id(), bob);
    assertTrue(plan.contains("idx_threads_channel_activity"), plan);
    assertFalse(plan.replace("SCAN CONSTANT ROW", "").contains("SCAN"), plan);
    assertFalse(plan.contains("USE TEMP B-TREE"), plan);
  }

  @Test
  void meHasFixedStatementCountAcross200ChannelsAndNeverScansThreadTables() {
    channels.createChannel(ada, "ch-0", "ch-0");
    var beforeOne = db.statements();
    var oneChannel = channels.me(ada);
    assertEquals(ME_STATEMENTS, db.statements() - beforeOne);
    assertEquals(1, oneChannel.value().channels().size());

    for (var i = 1; i < 200; i++) {
      channels.createChannel(ada, "ch-" + i, "ch-" + i);
    }
    var before200 = db.statements();
    var twoHundred = channels.me(ada);
    assertEquals(ME_STATEMENTS, db.statements() - before200);
    assertEquals(200, twoHundred.value().channels().size());

    var mePlan = explain(ChannelStore.ME_CHANNELS_SQL, ada);
    assertFalse(mePlan.contains("SCAN"), mePlan);
    assertTrue(mePlan.contains("idx_threads_channel_activity"), mePlan);

    var membersPlan =
        explain(ChannelStore.LIST_MEMBERS_SQL, oneChannel.value().channels().getFirst().id());
    assertFalse(membersPlan.contains("SCAN"), membersPlan);
    assertFalse(membersPlan.contains("USE TEMP B-TREE"), membersPlan);
  }

  @Test
  void readThreadAndReadChannelHaveFixedCountsAndNoScanPlans() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    channels.addMember(ada, channel.id(), bob);
    var t1 =
        threads
            .createThread(
                ada, channel.id(), "t1", "One", "one", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var t2 =
        threads
            .createThread(
                ada, channel.id(), "t2", "Two", "two", ThreadStore.Visibility.CHANNEL, List.of())
            .value();

    var beforeReadThread = db.statements();
    channels.readThread(bob, t1.id(), 1L);
    assertEquals(READ_THREAD_STATEMENTS, db.statements() - beforeReadThread);

    var seen = ChannelStoreTest.position(db);
    var beforeReadChannel = db.statements();
    channels.readChannel(bob, channel.id(), seen);
    assertEquals(READ_CHANNEL_STATEMENTS, db.statements() - beforeReadChannel);

    for (var i = 3; i <= 202; i++) {
      threads.createThread(
          ada,
          channel.id(),
          "t-" + i,
          "Thread " + i,
          "body " + i,
          ThreadStore.Visibility.CHANNEL,
          List.of());
    }

    var beforeReadThreadLarge = db.statements();
    channels.readThread(bob, t2.id(), 1L);
    assertEquals(
        5L,
        db.statements() - beforeReadThreadLarge,
        "already read: the check, the channel's flag, the position, and nothing written");

    var t3 =
        threads
            .createThread(
                ada,
                channel.id(),
                "t-203",
                "Thread 203",
                "body 203",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    var beforeReadThreadAdvance = db.statements();
    channels.readThread(bob, t3.id(), 1L);
    assertEquals(READ_THREAD_STATEMENTS, db.statements() - beforeReadThreadAdvance);

    var seenLarge = ChannelStoreTest.position(db);
    var beforeReadChannelLarge = db.statements();
    channels.readChannel(bob, channel.id(), seenLarge);
    assertEquals(READ_CHANNEL_STATEMENTS, db.statements() - beforeReadChannelLarge);

    assertFalse(explain(MessagingAccess.THREAD_DETAIL_SQL, t1.id(), bob).contains("SCAN"));
    var firstUnreadPlan = explain(ThreadStore.ADVANCE_UNREAD_ABOVE_SQL, channel.id(), bob, 10L);
    assertTrue(firstUnreadPlan.contains("idx_threads_channel_activity"), firstUnreadPlan);
    assertFalse(firstUnreadPlan.contains("SCAN"), firstUnreadPlan);
    assertFalse(firstUnreadPlan.contains("USE TEMP B-TREE"), firstUnreadPlan);

    assertFalse(explain(MessagingAccess.CHANNEL_ACCESS_SQL, channel.id(), bob).contains("SCAN"));
    assertFalse(
        explain(ChannelStore.UPDATE_READ_THROUGH_SQL, channel.id(), bob, 10L).contains("SCAN"));
  }

  @Test
  void aMessageInAThreadReadThroughTheMarkLeavesWhatWasReadRead() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    channels.addMember(ada, channel.id(), bob);
    var thread =
        threads
            .createThread(
                ada, channel.id(), "t1", "Long", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    bulk(thread.id(), 2, 4_997);
    channels.readChannel(bob, channel.id(), ChannelStoreTest.position(db));
    assertEquals(4_997L, seenBy(bob, channel.id()).lastReadSeq());
    assertEquals(0L, rowsOf("thread_reads", bob), "reading the channel stores a mark and no row");

    for (var number = 1; number <= 3; number++) {
      threadMessages.postMessage(
          ada, thread.id(), "new-" + number, "new", ThreadMessages.ReplyWhen.NOW, List.of());
    }

    var before = db.statements();
    var seen = seenBy(bob, channel.id());
    assertEquals(THREADS_PAGE_STATEMENTS, db.statements() - before);
    assertEquals(5_000L, seen.last().seq());
    assertEquals(4_997L, seen.lastReadSeq(), "three unread: what the mark covered stays read");
    assertTrue(channels.me(bob).value().channels().getFirst().unread());

    var plan = explain(ThreadStore.THREADS_FIRST_PAGE_SQL, channel.id(), bob, 51);
    assertTrue(plan.contains("SEARCH x USING PRIMARY KEY (thread_id=?)"), plan);
    assertFalse(plan.contains("SCAN"), plan);
    assertFalse(plan.contains("USE TEMP B-TREE"), plan);
  }

  @Test
  void readingAChannelIsOneMarkAndOneEventForOneUnreadThreadOrAHundredThousand() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    channels.addMember(ada, channel.id(), bob);
    threads.createThread(
        ada, channel.id(), "t1", "", "one", ThreadStore.Visibility.CHANNEL, List.of());

    assertEquals(List.of(READ_CHANNEL_STATEMENTS, 3L), costOfReadingTheChannel(channel.id()));

    var position = new StreamLog(db, StreamLog.Listener.NONE).position();
    db.execute(
        "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100000)"
            + " INSERT INTO threads (id, channel_id, visibility, owner_id, last_seq,"
            + " last_author_id, last_text, last_at, activity, created_at)"
            + " SELECT printf('00000000-0000-7000-9000-%012d', i), ?1, 'channel', ?2, 1, ?2,"
            + " 'x', 1, ?3 + i, 1 FROM n",
        channel.id(), ada, position);
    db.execute(
        "INSERT INTO stream_events (seq, channel_id, type, payload, at)"
            + " VALUES (?1, ?2, 'message.added', '{}', 1)",
        position + 100_000,
        channel.id());
    var bobMe = channels.me(bob).value();
    assertTrue(bobMe.channels().getFirst().unread());
    assertEquals(ActiveChannelThreads.UNREAD_THREADS_COUNT_CAP, bobMe.unreadThreads());

    assertEquals(List.of(READ_CHANNEL_STATEMENTS, 3L), costOfReadingTheChannel(channel.id()));
    var bobMeAfter = channels.me(bob).value();
    assertFalse(bobMeAfter.channels().getFirst().unread());
    assertEquals(0L, bobMeAfter.unreadThreads());
    assertEquals(0L, rowsOf("thread_reads", bob));
  }

  @Test
  void removingAPersonIsOneAppendForEachOfTheirChannelsWhateverTheChannelsHold() {
    var fdes = new FdeStore(db);
    assertEquals(REMOVE_PERSON_STATEMENTS, costOfRemoving(fdes.add("none", "", null, "member")));

    assertEquals(REMOVE_PERSON_STATEMENTS + 3, costOfRemoving(memberOfChannels(fdes, "few", 3)));

    var crowded = memberOfChannels(fdes, "crowded", 3);
    var held =
        db.query(
            "SELECT channel_id FROM channel_members WHERE member_id = ?",
            row -> row.text(0),
            crowded.id());
    for (var channel : held) {
      db.execute(
          "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000)"
              + " INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
              + " SELECT printf('p-%s-%d', ?1, i), printf('p-%s-%d', ?1, i), '', NULL, 'member',"
              + " 'active', 1 FROM n",
          channel);
      db.execute(
          "INSERT INTO channel_members"
              + " (channel_id, member_id, kind, name, joined_at, read_through, unread_above)"
              + " SELECT ?1, id, 'person', handle, 1, 0, 0 FROM fdes WHERE id LIKE 'p-' || ?1 || '-%'",
          channel);
      var thread =
          threads
              .createThread(
                  ada,
                  channel,
                  "t-" + channel,
                  "",
                  "one",
                  ThreadStore.Visibility.RESTRICTED,
                  List.of())
              .value();
      threads.addParticipant(ada, thread.id(), crowded.id());
      bulk(thread.id(), 2, 2_000);
    }
    assertEquals(
        REMOVE_PERSON_STATEMENTS + 3,
        costOfRemoving(crowded),
        "2,000 members and 2,000 messages a channel add no statement");

    assertEquals(REMOVE_PERSON_STATEMENTS + 40, costOfRemoving(memberOfChannels(fdes, "many", 40)));

    var plan =
        String.join(
            "\n",
            db.query(
                "EXPLAIN QUERY PLAN " + ChannelStore.ACTIVE_MEMBERSHIPS_SQL,
                row -> Objects.toString(row.text(3), ""),
                ada));
    assertFalse(plan.contains("SCAN"), plan);
    assertFalse(plan.contains("USE TEMP B-TREE"), plan);
  }

  private FdeStore.Fde memberOfChannels(FdeStore fdes, String handle, int count) {
    var person = fdes.add(handle, "", null, "member");
    for (var i = 0; i < count; i++) {
      var channel = channels.createChannel(ada, handle + i, handle + i).value();
      channels.addMember(ada, channel.id(), person.id());
    }
    return person;
  }

  private long costOfRemoving(FdeStore.Fde person) {
    var statements = db.statements();
    new FdeStore(db).remove(person.id());
    return db.statements() - statements;
  }

  /** The statements bob's channel-read ran and the rows it wrote: the event and the mark. */
  private List<Long> costOfReadingTheChannel(String channelId) {
    var seen = ChannelStoreTest.position(db);
    var written = changes();
    var statements = db.statements();
    channels.readChannel(bob, channelId, seen);
    return List.of(db.statements() - statements, changes() - written);
  }

  private long changes() {
    return db.queryOne("SELECT total_changes()", row -> row.integer(0)).orElseThrow();
  }

  private long rowsOf(String table, String person) {
    return db.queryOne(
            "SELECT COUNT(*) FROM " + table + " WHERE person_id = ?", row -> row.integer(0), person)
        .orElseThrow();
  }

  private ThreadStore.Thread seenBy(String person, String channelId) {
    return threads.threads(person, channelId, null, null).value().threads().getFirst();
  }

  /** Messages {@code from} to {@code to} of a thread, written as its author's posts would be. */
  private void bulk(String threadId, long from, long to) {
    var position = new StreamLog(db, StreamLog.Listener.NONE).position();
    db.transaction(
        () -> {
          for (var seq = from; seq <= to; seq++) {
            db.execute(
                ThreadMessages.INSERT_MESSAGE_SQL,
                threadId,
                seq,
                ada,
                ThreadMessages.MessageKind.TEXT.wire(),
                "bulk " + seq,
                null,
                null,
                Instant.ofEpochMilli(seq),
                position + seq,
                null,
                null,
                null,
                null,
                null,
                null);
          }
          db.execute(
              ThreadStore.UPDATE_THREAD_LAST_SQL,
              to,
              ada,
              "bulk " + to,
              Instant.ofEpochMilli(to),
              position + to,
              threadId);
          db.execute(
              "INSERT INTO stream_events (seq, channel_id, type, payload, at)"
                  + " SELECT ?1, channel_id, 'message.added', '{}', 1 FROM threads WHERE id = ?2",
              position + to,
              threadId);
        });
  }

  @Test
  @Timeout(value = 1, unit = TimeUnit.MINUTES)
  void concurrentPostsToTheSameThreadProduceDenseSeqsWithNoHoles() throws Exception {
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    channels.addMember(ada, channel.id(), bob);
    var thread =
        threads
            .createThread(
                ada,
                channel.id(),
                "t1",
                "Race",
                "opening",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();

    var perWriter = 25;
    var ready = new CountDownLatch(2);
    var start = new CountDownLatch(1);
    var writers = List.of(ada, bob);

    try (var executor = Executors.newVirtualThreadPerTaskExecutor()) {
      var futures = new ArrayList<Future<?>>();
      for (var w = 0; w < writers.size(); w++) {
        var author = writers.get(w);
        var prefix = "w" + w + "-";
        futures.add(
            executor.submit(
                () -> {
                  ready.countDown();
                  start.await();
                  for (var i = 0; i < perWriter; i++) {
                    threadMessages.postMessage(
                        author,
                        thread.id(),
                        prefix + i,
                        "msg " + i,
                        ThreadMessages.ReplyWhen.NOW,
                        List.of());
                  }
                  return null;
                }));
      }
      assertTrue(ready.await(10, TimeUnit.SECONDS));
      start.countDown();
      for (var future : futures) {
        future.get(30, TimeUnit.SECONDS);
      }
    }

    var expectedTotal = 1L + (long) writers.size() * perWriter;
    var seqs =
        db.query(
            "SELECT seq FROM messages WHERE thread_id = ? ORDER BY seq ASC",
            row -> row.integer(0),
            thread.id());
    assertEquals(LongStream.rangeClosed(1L, expectedTotal).boxed().toList(), seqs);
    assertEquals(
        expectedTotal,
        db.queryOne("SELECT last_seq FROM threads WHERE id = ?", row -> row.integer(0), thread.id())
            .orElseThrow());
  }

  @Test
  void mentionsAgentChangesMayDirectAndWhoReadsHaveFixedCountsAndNoScanPlans() {
    Acting.as(
        "ada",
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        """
                        name: app
                        agent:
                          type: claude-code
                          install: [claude-code, codex]
                        """)));
    var channel = channels.createChannel(ada, "c-agent", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    channels.addMember(ada, channel.id(), bob);
    channels.addMember(ada, channel.id(), carol);
    var open =
        threads
            .createThread(
                ada,
                channel.id(),
                "t-open",
                "Open",
                "first",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    var secret =
        threads
            .createThread(
                ada,
                channel.id(),
                "t-sec",
                "Secret",
                "first",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    threads.addParticipant(ada, secret.id(), bob);

    assertAgentCeilings(open.id(), secret.id(), "small");

    bulk(open.id(), threads.thread(ada, open.id()).value().last().seq() + 1L, 5_001L);
    bulk(secret.id(), threads.thread(ada, secret.id()).value().last().seq() + 1L, 5_001L);
    channels.readThread(ada, open.id(), 5_001L);
    channels.readThread(ada, secret.id(), 5_001L);
    assertAgentCeilings(open.id(), secret.id(), "large");

    var activeMembersPlan =
        explain(
            Mentions.ACTIVE_MENTIONED_MEMBERS_SQL,
            channel.id(),
            YamlUtil.dumpJson(List.of(bob, carol)));
    assertFalse(activeMembersPlan.contains("SCAN channel_members"), activeMembersPlan);

    var directPlan = explain(MessagingAccess.THREAD_DIRECT_SQL, open.id(), bob);
    assertFalse(directPlan.contains("SCAN"), directPlan);

    var audiencePlan = explain(MessagingAccess.THREAD_AUDIENCE_SQL, secret.id());
    assertFalse(audiencePlan.contains("SCAN"), audiencePlan);
  }

  @Test
  void turnOperationsHaveFixedStatementCountsAndIndexedPlansRegardlessOfHistoryOrChatLogSize() {
    Acting.as(
        "ada",
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        """
                        name: app
                        agent:
                          type: claude-code
                          install: [claude-code]
                        """)));
    var channel = channels.createChannel(ada, "c-turn", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    var thread =
        threads
            .createThread(
                ada,
                channel.id(),
                "t-turn",
                "Turn",
                "first",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code"))
            .value();
    threadMessages.postMessage(
        ada, thread.id(), "m2", "second", ThreadMessages.ReplyWhen.NOW, List.of());

    var chats = new ChatStore(db);
    var turns = new TurnStore(db, log);
    var at = Instant.parse("2026-12-08T12:00:00Z");
    chats.open(
        new ChatStore.Chat(
            "s-turn",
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
            at,
            null,
            thread.id()));

    assertTurnCeilings(channel.id(), thread.id(), "s-turn", chats, turns, at, 0L, 2L, "small");

    bulk(thread.id(), 5L, 5_000L);
    db.execute("UPDATE threads SET agent_handed = 5000 WHERE id = ?", thread.id());
    db.execute("UPDATE thread_agents SET handed = 5000 WHERE thread_id = ?", thread.id());
    threadMessages.postMessage(
        ada, thread.id(), "m-5001", "latest", ThreadMessages.ReplyWhen.NOW, List.of());
    db.transaction(
        () -> {
          for (var i = 0; i < 2_000; i++) {
            chats.append("s-turn", "tool", "{\"id\":\"old-" + i + "\"}", at);
          }
        });

    assertTurnCeilings(
        channel.id(), thread.id(), "s-turn", chats, turns, at, 5_000L, 5_001L, "large");

    var threadsPagePlan = explain(ThreadStore.THREADS_FIRST_PAGE_SQL, channel.id(), ada, 51);
    assertTrue(threadsPagePlan.contains("idx_threads_channel_activity"), threadsPagePlan);
    assertTrue(threadsPagePlan.contains("idx_thread_turns_open"), threadsPagePlan);
    assertFalse(threadsPagePlan.contains("SCAN"), threadsPagePlan);
    assertFalse(threadsPagePlan.contains("USE TEMP B-TREE"), threadsPagePlan);

    var waitingMsgsPlan =
        explain(TurnStore.WAITING_MESSAGES_SQL, thread.id(), 5_000L, Long.MAX_VALUE, 500);
    assertFalse(waitingMsgsPlan.contains("SCAN"), waitingMsgsPlan);
    assertFalse(waitingMsgsPlan.contains("USE TEMP B-TREE"), waitingMsgsPlan);

    var closedKindPlan =
        explain(ChatStore.Items.BETWEEN_KIND_SQL, "s-turn", "text", 2_001L, 2_005L, 2_000);
    assertTrue(closedKindPlan.contains("idx_chat_items_kind"), closedKindPlan);
    assertFalse(closedKindPlan.contains("SCAN"), closedKindPlan);
    assertFalse(closedKindPlan.contains("USE TEMP B-TREE"), closedKindPlan);

    var closedCountPlan =
        explain(ChatStore.Items.COUNT_KIND_BETWEEN_SQL, "s-turn", "tool", 2_001L, 2_005L);
    assertTrue(closedCountPlan.contains("idx_chat_items_kind"), closedCountPlan);
    assertFalse(closedCountPlan.contains("SCAN"), closedCountPlan);
    assertFalse(closedCountPlan.contains("USE TEMP B-TREE"), closedCountPlan);

    var stepsItemsPlan = explain(ChatStore.Items.BETWEEN_SQL, "s-turn", 2_001L, 2_005L, 500);
    assertFalse(stepsItemsPlan.contains("SCAN"), stepsItemsPlan);
    assertFalse(stepsItemsPlan.contains("USE TEMP B-TREE"), stepsItemsPlan);

    var openForThreadPlan = explain(ChatStore.OPEN_FOR_THREAD_SQL, thread.id());
    assertTrue(openForThreadPlan.contains("idx_chat_sessions_thread"), openForThreadPlan);
    assertFalse(openForThreadPlan.contains("SCAN"), openForThreadPlan);
    assertFalse(openForThreadPlan.contains("USE TEMP B-TREE"), openForThreadPlan);

    var stepsOfPlan = explain(TurnStore.STEPS_OF_SQL, thread.id(), 4L);
    assertFalse(stepsOfPlan.contains("SCAN"), stepsOfPlan);
    assertFalse(stepsOfPlan.contains("USE TEMP B-TREE"), stepsOfPlan);

    var threadDetailPlan = explain(MessagingAccess.THREAD_DETAIL_SQL, thread.id(), ada);
    assertTrue(threadDetailPlan.contains("idx_thread_turns_open"), threadDetailPlan);
    assertFalse(threadDetailPlan.contains("SCAN"), threadDetailPlan);
    assertFalse(threadDetailPlan.contains("USE TEMP B-TREE"), threadDetailPlan);

    var unownedTurnsPlan = explain(UnsettledTurns.UNOWNED_TURNS_SQL);
    assertTrue(
        unownedTurnsPlan.contains("SCAN u USING INDEX idx_thread_turns_open"), unownedTurnsPlan);
    assertFalse(
        unownedTurnsPlan.replace("SCAN u USING INDEX idx_thread_turns_open", "").contains("SCAN"),
        unownedTurnsPlan);
    assertFalse(unownedTurnsPlan.contains("USE TEMP B-TREE"), unownedTurnsPlan);

    var unownedChatsPlan = explain(UnsettledTurns.UNOWNED_CHATS_SQL);
    assertTrue(unownedChatsPlan.contains("idx_chat_sessions_thread"), unownedChatsPlan);
    assertFalse(unownedChatsPlan.contains("SCAN"), unownedChatsPlan);
    assertFalse(unownedChatsPlan.contains("USE TEMP B-TREE"), unownedChatsPlan);

    var orphansPlan = explain(UnsettledTurns.ORPHANS_SQL);
    assertTrue(orphansPlan.contains("SCAN u USING INDEX idx_thread_turns_open"), orphansPlan);
    assertFalse(
        orphansPlan.replace("SCAN u USING INDEX idx_thread_turns_open", "").contains("SCAN"),
        orphansPlan);
    assertFalse(orphansPlan.contains("USE TEMP B-TREE"), orphansPlan);

    var waitingThreadsPlan = explain(UnsettledTurns.WAITING_THREADS_SQL);
    assertTrue(waitingThreadsPlan.contains("USING INDEX idx_threads_agent"), waitingThreadsPlan);
    assertFalse(waitingThreadsPlan.contains("SCAN t\n"), waitingThreadsPlan);
    assertTrue(waitingThreadsPlan.contains("idx_thread_turns_open"), waitingThreadsPlan);
    assertTrue(waitingThreadsPlan.contains("SEARCH m USING PRIMARY KEY"), waitingThreadsPlan);
    assertFalse(waitingThreadsPlan.contains("USE TEMP B-TREE"), waitingThreadsPlan);

    var computerWaitingOfPlan = explain(ComputerStore.WAITING_OF_SQL, ada);
    assertTrue(
        computerWaitingOfPlan.contains("USING INDEX idx_threads_agent"), computerWaitingOfPlan);
    assertFalse(computerWaitingOfPlan.contains("SCAN t\n"), computerWaitingOfPlan);
    assertFalse(computerWaitingOfPlan.contains("USE TEMP B-TREE"), computerWaitingOfPlan);

    var defaultWaitingPlan = explain(DefaultCompanyTemplate.WAITING_THREADS_SQL);
    assertTrue(defaultWaitingPlan.contains("USING INDEX idx_threads_agent"), defaultWaitingPlan);
    assertFalse(defaultWaitingPlan.contains("SCAN t\n"), defaultWaitingPlan);
    assertTrue(defaultWaitingPlan.contains("idx_thread_turns_open"), defaultWaitingPlan);
    assertTrue(defaultWaitingPlan.contains("SEARCH m USING PRIMARY KEY"), defaultWaitingPlan);
    assertFalse(defaultWaitingPlan.contains("USE TEMP B-TREE"), defaultWaitingPlan);
  }

  @Test
  void askOperationsHaveFixedStatementCountsAndIndexedPlansRegardlessOfHistory() {
    Acting.as(
        "ada",
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        """
                        name: app
                        agent:
                          type: claude-code
                          install: [claude-code]
                        """)));
    var channel = channels.createChannel(ada, "c-ask", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    var thread =
        threads
            .createThread(
                ada,
                channel.id(),
                "t-ask",
                "Ask",
                "first",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code"))
            .value();
    threadMessages.postMessage(
        ada, thread.id(), "m2", "second", ThreadMessages.ReplyWhen.NOW, List.of());

    var chats = new ChatStore(db);
    var turns = new TurnStore(db, log);
    var at = Instant.parse("2026-12-08T12:00:00Z");
    chats.open(
        new ChatStore.Chat(
            "s-ask",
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
            at,
            null,
            thread.id()));

    assertAskCeilings(thread.id(), "s-ask", turns, at, 0L, 2L, 1L, "small");

    bulk(thread.id(), threads.thread(ada, thread.id()).value().last().seq() + 1L, 5_000L);
    db.execute("UPDATE threads SET agent_handed = 5000 WHERE id = ?", thread.id());
    db.execute("UPDATE thread_agents SET handed = 5000 WHERE thread_id = ?", thread.id());
    threadMessages.postMessage(
        ada, thread.id(), "m-5001", "latest", ThreadMessages.ReplyWhen.NOW, List.of());

    assertAskCeilings(thread.id(), "s-ask", turns, at, 5_000L, 5_001L, 2L, "large");

    var openBySessionPlan = explain(AskStore.OPEN_TURN_BY_SESSION_SQL, "s-ask");
    assertTrue(openBySessionPlan.contains("idx_thread_turns_session"), openBySessionPlan);
    assertFalse(openBySessionPlan.contains("SCAN"), openBySessionPlan);
    assertFalse(openBySessionPlan.contains("USE TEMP B-TREE"), openBySessionPlan);

    var findAskPlan = explain(AskStore.FIND_OPEN_ASK_BY_REQUEST_SQL, thread.id(), 5_001L, 2L, "r1");
    assertTrue(findAskPlan.contains("USING PRIMARY KEY (thread_id=? AND seq>?)"), findAskPlan);
    assertFalse(findAskPlan.contains("SCAN"), findAskPlan);
    assertFalse(findAskPlan.contains("USE TEMP B-TREE"), findAskPlan);

    var openAsksPlan = explain(AskStore.OPEN_ASKS_OF_TURN_SQL, thread.id(), 5_001L, 2L);
    assertTrue(openAsksPlan.contains("USING PRIMARY KEY (thread_id=? AND seq>?)"), openAsksPlan);
    assertFalse(openAsksPlan.contains("SCAN"), openAsksPlan);
    assertFalse(openAsksPlan.contains("USE TEMP B-TREE"), openAsksPlan);

    var turnScopePlan = explain(AskStore.TURN_SCOPE_SQL, thread.id(), 2L);
    assertFalse(turnScopePlan.contains("SCAN"), turnScopePlan);
    assertFalse(turnScopePlan.contains("USE TEMP B-TREE"), turnScopePlan);

    var askLookupPlan = explain(AskStore.ASK_LOOKUP_SQL, thread.id(), 5_002L);
    assertFalse(askLookupPlan.contains("SCAN"), askLookupPlan);
    assertFalse(askLookupPlan.contains("USE TEMP B-TREE"), askLookupPlan);

    var askForAnswerPlan = explain(AskStore.ASK_FOR_ANSWER_SQL, thread.id(), 5_002L);
    assertFalse(askForAnswerPlan.contains("SCAN"), askForAnswerPlan);
    assertFalse(askForAnswerPlan.contains("USE TEMP B-TREE"), askForAnswerPlan);

    var updateDetailPlan = explain(AskStore.UPDATE_DETAIL_SQL, "{}", thread.id(), 5_002L);
    assertFalse(updateDetailPlan.contains("SCAN"), updateDetailPlan);
    assertFalse(updateDetailPlan.contains("USE TEMP B-TREE"), updateDetailPlan);
  }

  /**
   * A thread's open ask is read with it: a page of threads each with an open ask takes the
   * statements a page of quiet threads takes, and the ask is found by a walk of the open turn's own
   * messages and a lookup of one by its key.
   */
  @Test
  void aPageOfThreadsWithOpenAsksTakesTheStatementsOfAQuietPageAndWalksOnlyTheOpenTurns() {
    Acting.as(
        "ada",
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        """
                        name: app
                        agent:
                          type: claude-code
                        """)));
    var channel = channels.createChannel(ada, "c-asks", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    var chats = new ChatStore(db);
    var turns = new TurnStore(db, log);
    var at = Instant.parse("2026-12-08T12:00:00Z");
    var asked = new ArrayList<String>();
    for (var i = 0; i < 20; i++) {
      var thread =
          threads
              .createThread(
                  ada,
                  channel.id(),
                  "t-asks-" + i,
                  "Asks " + i,
                  "go",
                  ThreadStore.Visibility.CHANNEL,
                  List.of("claude-code"))
              .value();
      var session = "s-asks-" + i;
      chats.open(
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
              at,
              null,
              thread.id()));
      turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
      var ask =
          turns
              .asks()
              .asked(session, "r-" + i, "Run?", List.of("allow"), Map.of("type", "permission"), at)
              .orElseThrow();
      asked.add(ask.id().format());
    }

    var before = db.statements();
    var page = threads.threads(ada, channel.id(), null, 50).value().threads();
    assertEquals(THREADS_PAGE_STATEMENTS, db.statements() - before);
    assertEquals(
        asked.reversed(), page.stream().map(thread -> thread.ask().message().format()).toList());

    var expectedWalks =
        List.of(
            "SEARCH o USING PRIMARY KEY (thread_id=? AND seq>?)",
            "SEARCH a USING PRIMARY KEY (thread_id=? AND seq=?)");
    for (var plan :
        List.of(
            explain(ThreadStore.THREADS_FIRST_PAGE_SQL, channel.id(), ada, 51),
            explain(MessagingAccess.THREAD_DETAIL_SQL, page.getFirst().id(), ada),
            explain(MessagingAccess.THREAD_SHARED_SQL, page.getFirst().id()))) {
      expectedWalks.forEach(walk -> assertTrue(plan.contains(walk), plan));
      assertFalse(plan.contains("SCAN"), plan);
      assertFalse(plan.contains("USE TEMP B-TREE"), plan);
    }
  }

  @Test
  void taskOperationsAndBoardHaveFixedStatementCountsAndIndexedPlans() {
    var clock = new AtomicReference<>(Instant.parse("2026-12-08T12:00:00Z"));
    var tasks = new TaskStore(db, log, clock::get);
    var channel = channels.createChannel(ada, "c-task", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    channels.addMember(ada, channel.id(), bob);
    var t1 =
        threads
            .createThread(
                ada,
                channel.id(),
                "t-k1",
                "Task 1",
                "one",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    var t2 =
        threads
            .createThread(
                ada,
                channel.id(),
                "t-k2",
                "Task 2",
                "two",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();

    var beforePut = db.statements();
    tasks.put(ada, t1.id(), new TaskStore.Change(null, null, null, null, null, null));
    assertEquals(TASK_PUT_ON_BOARD_STATEMENTS, db.statements() - beforePut, "put-on-board");

    var beforeChange = db.statements();
    tasks.put(ada, t1.id(), new TaskStore.Change(null, null, bob, null, null, null));
    assertEquals(
        TASK_CHANGE_STATEMENTS + INBOX_TOLD_STATEMENTS + CHANNEL_NEEDS_YOU_FLIP_STATEMENTS + 1L,
        db.statements() - beforeChange,
        "a task that comes to wait on someone is in their inbox and flips channel.needs_you");
    tasks.put(
        ada,
        t1.id(),
        new TaskStore.Change(null, null, MessagingLimits.TASK_NEEDS_NOBODY, null, null, null));

    var beforeClaim = db.statements();
    var claimed = tasks.claim(ada, t1.id(), "cl-1", false, TaskStore.Claimer.AGENT);
    assertEquals(TASK_CLAIM_STATEMENTS, db.statements() - beforeClaim, "claim");

    var beforeRenew = db.statements();
    tasks.renew(ada, t1.id(), claimed.token());
    assertEquals(TASK_RENEW_STATEMENTS, db.statements() - beforeRenew, "renew");

    var beforeRelease = db.statements();
    tasks.release(ada, t1.id(), claimed.token());
    assertEquals(TASK_RELEASE_STATEMENTS, db.statements() - beforeRelease, "release");

    tasks.claim(ada, t1.id(), "cl-2", false, TaskStore.Claimer.AGENT);
    clock.set(clock.get().plus(MessagingLimits.TASK_CLAIM_LAPSE));
    var beforeLapse = db.statements();
    assertEquals(1, tasks.lapse());
    assertEquals(TASK_LAPSE_ONE_STATEMENTS, db.statements() - beforeLapse, "one lapse");

    tasks.put(ada, t2.id(), new TaskStore.Change(null, null, null, null, null, null));
    var beforeBoardSmall = db.statements();
    var smallBoard = new TaskBoard(db, log).page(ada, channel.id(), null, 50);
    assertEquals(BOARD_PAGE_STATEMENTS, db.statements() - beforeBoardSmall, "board at 2 tasks");
    assertEquals(2, smallBoard.value().cards().size());

    tasks.put(ada, t1.id(), new TaskStore.Change(null, null, null, List.of(t2.id()), null, null));
    var beforeChangeOfAWaiter = db.statements();
    tasks.put(ada, t1.id(), new TaskStore.Change(null, null, bob, null, null, null));
    assertEquals(
        TASK_CHANGE_STATEMENTS + INBOX_TOLD_STATEMENTS + CHANNEL_NEEDS_YOU_FLIP_STATEMENTS + 1L,
        db.statements() - beforeChangeOfAWaiter,
        "a change that leaves what the task waits for alone rewrites none of it");

    var beforeRemove = db.statements();
    tasks.remove(ada, t1.id());
    assertEquals(
        TASK_REMOVE_STATEMENTS + INBOX_TOLD_STATEMENTS + CHANNEL_NEEDS_YOU_FLIP_STATEMENTS,
        db.statements() - beforeRemove,
        "a task taken off the board is in the inbox of nobody it waited on");

    var pos = log.position();
    db.transaction(
        () -> {
          db.execute(
              "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1999)"
                  + " INSERT INTO threads (id, channel_id, visibility, owner_id, last_seq,"
                  + " last_author_id, last_text, last_at, activity, created_at)"
                  + " SELECT printf('00000000-0000-7000-9000-%012d', i), ?1, 'channel', ?2, 1, ?2,"
                  + " 'x', 1, ?3 + i, 1 FROM n",
              channel.id(), ada, pos);
          db.execute(
              "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1999)"
                  + " INSERT INTO thread_tasks (thread_id, channel_id, stage, stage_at, accountable)"
                  + " SELECT printf('00000000-0000-7000-9000-%012d', i), ?1,"
                  + " CASE i % 4 WHEN 0 THEN 'ready' WHEN 1 THEN 'in_review' WHEN 2 THEN 'done'"
                  + " ELSE 'dropped' END, i % 7, ?2 FROM n",
              channel.id(), ada);
        });

    var beforeBoardLarge = db.statements();
    var largeBoard = new TaskBoard(db, log).page(ada, channel.id(), null, 50);
    assertEquals(BOARD_PAGE_STATEMENTS, db.statements() - beforeBoardLarge, "board at 2,000 tasks");
    assertEquals(50, largeBoard.value().cards().size());

    var nextToken = largeBoard.value().nextToken().orElseThrow();
    var beforeBoardNext = db.statements();
    var nextBoard = new TaskBoard(db, log).page(ada, channel.id(), nextToken, 50);
    assertEquals(
        BOARD_PAGE_STATEMENTS, db.statements() - beforeBoardNext, "board next page at 2,000 tasks");
    assertEquals(50, nextBoard.value().cards().size());

    var boardFirstPlan = explain(TaskBoard.BOARD_FIRST_PAGE_SQL, channel.id(), ada, 51);
    assertTrue(boardFirstPlan.contains("idx_thread_tasks_board"), boardFirstPlan);
    assertFalse(boardFirstPlan.contains("SCAN"), boardFirstPlan);
    assertFalse(boardFirstPlan.contains("USE TEMP B-TREE"), boardFirstPlan);

    var boardBeforePlan =
        explain(
            TaskBoard.BOARD_BEFORE_PAGE_SQL,
            channel.id(),
            ada,
            1,
            3,
            "00000000-0000-7000-9000-000000000500",
            51);
    assertTrue(
        boardBeforePlan.contains(
            "idx_thread_tasks_board (channel_id=? AND board_order>? AND"
                + " (board_order,stage_at,thread_id)<(?,?,?))"),
        boardBeforePlan);
    assertFalse(boardBeforePlan.contains("SCAN"), boardBeforePlan);
    assertFalse(boardBeforePlan.contains("USE TEMP B-TREE"), boardBeforePlan);

    var dueClaimsPlan =
        explain(TaskLapse.DUE_CLAIMS_SQL, Instant.parse("2026-12-09T12:00:00Z"), 100);
    assertTrue(dueClaimsPlan.contains("idx_thread_tasks_lapse"), dueClaimsPlan);
    assertFalse(dueClaimsPlan.contains("SCAN"), dueClaimsPlan);
    assertFalse(dueClaimsPlan.contains("USE TEMP B-TREE"), dueClaimsPlan);

    for (var waitersPlan :
        List.of(
            explain(TaskWaits.HAS_WAITERS_SQL, t2.id()), explain(TaskWaits.WAITERS_SQL, t2.id()))) {
      assertTrue(waitersPlan.contains("idx_task_waits_target"), waitersPlan);
      assertFalse(waitersPlan.contains("SCAN"), waitersPlan);
      assertFalse(waitersPlan.contains("USE TEMP B-TREE"), waitersPlan);
    }
  }

  @Test
  void inboxReadsAndWritesHaveFixedCountsAndIndexedPlansWhateverTheInboxHolds() {
    var clock = new AtomicReference<>(Instant.parse("2026-12-12T09:00:00Z"));
    var inbox = new InboxStore(db, log, clock::get);
    var channel = channels.createChannel(ada, "c-inbox", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    channels.addMember(ada, channel.id(), bob);
    var thread =
        threads
            .createThread(
                ada, channel.id(), "t-in", "In", "one", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    threadMessages.postMessage(
        ada, thread.id(), "m-in", "Bob?", ThreadMessages.ReplyWhen.NOW, List.of(bob));
    assertInboxCeilings(inbox, clock, "small");

    db.transaction(
        () -> {
          db.execute(
              "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000)"
                  + " INSERT INTO threads (id, channel_id, visibility, owner_id, last_seq,"
                  + " last_author_id, last_text, last_at, activity, created_at)"
                  + " SELECT printf('00000000-0000-7000-9100-%012d', i), ?1, 'channel', ?2, 1, ?2,"
                  + " 'x', 1, -i, 1 FROM n",
              channel.id(), ada);
          db.execute(
              "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000)"
                  + " INSERT INTO inbox_items (id, person_id, thread_id, channel_id, cause, kind,"
                  + " text, at, state, snoozed_until)"
                  + " SELECT printf('00000000-0000-7000-9200-%012d', i), ?1,"
                  + " printf('00000000-0000-7000-9100-%012d', i), ?2, 'review', 'review', 'x', i,"
                  + " CASE i % 2 WHEN 0 THEN 'snoozed' ELSE 'open' END,"
                  + " CASE i % 2 WHEN 0 THEN 9999999999999 END FROM n",
              bob, channel.id());
        });
    threadMessages.postMessage(
        ada, thread.id(), "m-in-2", "Bob again?", ThreadMessages.ReplyWhen.NOW, List.of(bob));
    assertInboxCeilings(inbox, clock, "large");

    var firstPlan = explain(InboxStore.FIRST_PAGE_SQL, bob, 51);
    assertTrue(firstPlan.contains("idx_inbox_items_person (person_id=?)"), firstPlan);
    var beforePlan =
        explain(InboxStore.BEFORE_PAGE_SQL, bob, 1, 5, "00000000-0000-7000-9200-000000000500", 51);
    assertTrue(beforePlan.contains("idx_inbox_items_person (person_id=? AND"), beforePlan);
    var countPlan = explain(InboxItems.OPEN_COUNT_SQL, bob);
    assertTrue(countPlan.contains("idx_inbox_items_person (person_id=? AND open=?)"), countPlan);
    var wakePlan = explain(InboxStore.WAKE_SQL, Instant.parse("2026-12-12T09:00:00Z"), 100);
    assertTrue(wakePlan.contains("idx_inbox_items_wake"), wakePlan);
    var repliedPlan = explain(InboxItems.REPLIED_SQL, thread.id(), ada);
    assertTrue(repliedPlan.contains("idx_inbox_items_reply (thread_id=?)"), repliedPlan);
    var doneFirstPlan = explain(InboxStore.DONE_FIRST_PAGE_SQL, bob, 1L, 51);
    assertTrue(doneFirstPlan.contains("idx_inbox_person_done (person_id=?"), doneFirstPlan);
    var doneBeforePlan =
        explain(
            InboxStore.DONE_BEFORE_PAGE_SQL,
            bob,
            1L,
            5L,
            "00000000-0000-7000-9200-000000000500",
            51);
    assertTrue(doneBeforePlan.contains("idx_inbox_person_done (person_id=?"), doneBeforePlan);
    for (var plan :
        List.of(
            firstPlan,
            beforePlan,
            doneFirstPlan,
            doneBeforePlan,
            countPlan,
            wakePlan,
            repliedPlan,
            explain(InboxStore.PRUNE_EXPIRED_DONE_SQL, bob, 1L),
            explain(
                InboxStore.PRUNE_EXCESS_DONE_SQL,
                bob,
                "00000000-0000-7000-9200-000000000500",
                MessagingLimits.INBOX_DONE_MAX - 1),
            explain(InboxStore.ITEM_SQL, bob, "00000000-0000-7000-9200-000000000500"),
            explain(InboxItems.DELETE_CAUSE_SQL, bob, thread.id(), "ask", 3L),
            explain(InboxItems.READ_SQL, bob, thread.id(), 3L),
            explain(InboxItems.CHANNEL_READ_SQL, bob, channel.id(), 3L),
            explain(InboxItems.LOST_CHANNEL_SQL, bob, channel.id()),
            explain(InboxItems.LOST_THREAD_SQL, bob, channel.id(), thread.id()),
            explain(
                InboxItems.INSERT_SQL,
                "00000000-0000-7000-9300-000000000001",
                bob,
                thread.id(),
                "needs",
                0L,
                "ask",
                null,
                "x",
                null,
                1L),
            explain(
                InboxItems.MENTION_SQL,
                thread.id(),
                3L,
                "x",
                1L,
                YamlUtil.dumpJson(
                    List.of(List.of(bob, "00000000-0000-7000-9300-000000000002")))))) {
      assertFalse(plan.replace("SCAN j", "the mentioned").contains("SCAN"), plan);
      assertFalse(plan.contains("USE TEMP B-TREE"), plan);
    }
  }

  private void assertInboxCeilings(InboxStore inbox, AtomicReference<Instant> clock, String tag) {
    var beforePage = db.statements();
    var page = inbox.page(bob, null, 50).value();
    assertEquals(INBOX_PAGE_STATEMENTS, db.statements() - beforePage, tag);
    var item = page.items().getFirst();

    var beforeSnooze = db.statements();
    var until = new InboxItem.Until(clock.get().plusSeconds(60));
    inbox.snooze(bob, item.id(), until);
    assertEquals(INBOX_SNOOZE_STATEMENTS, db.statements() - beforeSnooze, tag);

    var beforeSame = db.statements();
    inbox.snooze(bob, item.id(), until);
    assertEquals(INBOX_SNOOZE_AS_IT_IS_STATEMENTS, db.statements() - beforeSame, tag);

    clock.set(clock.get().plusSeconds(60));
    var beforeWake = db.statements();
    assertEquals(1, inbox.wake(), tag);
    assertEquals(INBOX_WAKE_ONE_STATEMENTS, db.statements() - beforeWake, tag);

    var beforeDone = db.statements();
    inbox.done(bob, item.id());
    assertEquals(INBOX_DONE_STATEMENTS, db.statements() - beforeDone, tag);

    var beforeDonePage = db.statements();
    inbox.page(bob, InboxStore.Filter.DONE, null, 50);
    assertEquals(INBOX_PAGE_STATEMENTS, db.statements() - beforeDonePage, tag);

    var beforeReopen = db.statements();
    inbox.reopen(bob, item.id());
    assertEquals(INBOX_REOPEN_STATEMENTS, db.statements() - beforeReopen, tag);
    inbox.done(bob, item.id());
  }

  private void assertAskCeilings(
      String threadId,
      String session,
      TurnStore turns,
      Instant at,
      long handedFrom,
      long handedTo,
      long expectedTurn,
      String tag) {
    var asks = turns.asks();
    var claimed = turns.claim(threadId, "claude-code", session, handedFrom, handedTo).orElseThrow();
    assertEquals(expectedTurn, claimed.turn(), tag);
    var reqFields = Map.<String, Object>of("type", "permission", "id", "r1-" + tag);

    var beforeAsked = db.statements();
    var ask1 =
        asks.asked(session, "r1-" + tag, "Run?", List.of("allow", "deny"), reqFields, at)
            .orElseThrow();
    assertEquals(ASK_ASKED_STATEMENTS, db.statements() - beforeAsked, tag);

    var beforeRead = db.statements();
    assertEquals("r1-" + tag, asks.ask(ada, threadId, ask1.seq()).requestId(), tag);
    assertEquals(ASK_READ_STATEMENTS, db.statements() - beforeRead, tag);

    var beforeAnswered = db.statements();
    var reply = new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of());
    asks.answered(ada, threadId, ask1.seq(), "c-ans-" + tag, reply, at);
    assertEquals(ASK_ANSWERED_STATEMENTS, db.statements() - beforeAnswered, tag);

    asks.asked(session, "r2-" + tag, "Run 2?", List.of("allow", "deny"), reqFields, at)
        .orElseThrow();
    var sentence = AskStore.withdrawnSentence("claude-code");
    var beforeWithdrawn = db.statements();
    assertEquals(1, asks.withdrawn(session, "r2-" + tag, sentence, at), tag);
    assertEquals(ASK_WITHDRAWN_STATEMENTS, db.statements() - beforeWithdrawn, tag);

    asks.asked(session, "r3-" + tag, "Run 3?", List.of("allow", "deny"), reqFields, at)
        .orElseThrow();
    var beforeWithdrawOpen = db.statements();
    assertEquals(1, asks.withdrawOpen(threadId, claimed.turn(), sentence, at), tag);
    assertEquals(ASK_WITHDRAW_OPEN_STATEMENTS, db.statements() - beforeWithdrawOpen, tag);

    turns.closed(session, expectedTurn, null, at.plusSeconds(1), null);
  }

  private void assertTurnCeilings(
      String channelId,
      String threadId,
      String session,
      ChatStore chats,
      TurnStore turns,
      Instant at,
      long handedFrom,
      long handedTo,
      String tag) {
    var beforeWaiting = db.statements();
    assertTrue(turns.waiting(threadId).isPresent(), tag);
    assertEquals(TURN_WAITING_STATEMENTS, db.statements() - beforeWaiting, tag);

    var beforeClaim = db.statements();
    assertTrue(
        turns.claim(threadId, "claude-code", session, handedFrom, handedTo).isPresent(), tag);
    assertEquals(TURN_CLAIM_STATEMENTS, db.statements() - beforeClaim, tag);

    var beforeThread = db.statements();
    assertTrue(threads.thread(ada, threadId).value().turnOpen(), tag);
    assertEquals(THREAD_STATEMENTS, db.statements() - beforeThread, tag);

    var beforeThreadsPage = db.statements();
    assertTrue(
        threads.threads(ada, channelId, null, 50).value().threads().getFirst().turnOpen(), tag);
    assertEquals(THREADS_PAGE_STATEMENTS, db.statements() - beforeThreadsPage, tag);

    var startItem = chats.append(session, "message", "{\"text\":\"go\"}", at);
    var beforeOpened = db.statements();
    assertTrue(turns.opened(session, startItem, at).isPresent(), tag);
    assertEquals(TURN_OPENED_STATEMENTS, db.statements() - beforeOpened, tag);

    chats.append(session, "text", "{\"text\":\"reply\"}", at);
    chats.append(session, "tool", "{\"id\":\"t-" + tag + "\"}", at);
    var endItem = chats.append(session, "turn_ended", "{}", at.plusSeconds(3));

    var beforeUnowned = db.statements();
    turns.unsettled().unowned();
    assertEquals(TURN_UNOWNED_STATEMENTS, db.statements() - beforeUnowned, tag);

    var beforeClosed = db.statements();
    assertTrue(
        turns
            .closed(
                session,
                endItem,
                new TurnStore.Usage(10L, 5L, 0.01, 3_000L),
                at.plusSeconds(3),
                null)
            .isPresent(),
        tag);
    assertEquals(TURN_CLOSED_TEXT_AND_STEPS_STATEMENTS, db.statements() - beforeClosed, tag);

    var stepsSeq = handedTo + 2L;
    var beforeStepsOf = db.statements();
    assertTrue(turns.stepsOf(ada, threadId, stepsSeq).isPresent(), tag);
    assertEquals(TURN_STEPS_OF_STATEMENTS, db.statements() - beforeStepsOf, tag);
  }

  private void assertAgentCeilings(String openId, String secretId, String tag) {
    var beforeMembers = db.statements();
    threadMessages.postMessage(
        ada, openId, "m-mem-" + tag, "hi", ThreadMessages.ReplyWhen.NOW, List.of(bob, carol));
    assertEquals(POST_MENTION_MEMBERS_STATEMENTS, db.statements() - beforeMembers, tag);

    var beforeJoin = db.statements();
    threadMessages.postMessage(
        ada, openId, "m-join-" + tag, "hi", ThreadMessages.ReplyWhen.NOW, List.of("claude-code"));
    assertEquals(POST_AGENT_JOIN_STATEMENTS, db.statements() - beforeJoin, tag);

    var beforePresent = db.statements();
    threadMessages.postMessage(
        ada, openId, "m-same-" + tag, "hi", ThreadMessages.ReplyWhen.NOW, List.of("claude-code"));
    assertEquals(POST_AGENT_PRESENT_STATEMENTS, db.statements() - beforePresent, tag);

    var beforeSetDirect = db.statements();
    threadAgents.setDirect(ada, openId, ThreadAgents.Direct.PARTICIPANTS);
    assertEquals(SET_DIRECT_STATEMENTS, db.statements() - beforeSetDirect, tag);

    var beforeMayDirect = db.statements();
    assertTrue(threadAgents.mayDirect(bob, openId, "claude-code"));
    assertEquals(MAY_DIRECT_STATEMENTS, db.statements() - beforeMayDirect, tag);

    var beforeRemove = db.statements();
    threadAgents.removeAgent(ada, openId, "claude-code");
    assertEquals(REMOVE_AGENT_STATEMENTS, db.statements() - beforeRemove, tag);

    var beforeAdd = db.statements();
    threadAgents.addAgent(ada, openId, "claude-code");
    assertEquals(ADD_AGENT_STATEMENTS, db.statements() - beforeAdd, tag);

    threadAgents.removeAgent(ada, openId, "claude-code");
    threadAgents.setDirect(ada, openId, ThreadAgents.Direct.OWNER);

    var beforeWhoOpen = db.statements();
    log.whoReads(openId, audience -> {});
    assertEquals(WHO_READS_STATEMENTS, db.statements() - beforeWhoOpen, tag);

    var beforeWhoSecret = db.statements();
    log.whoReads(secretId, audience -> {});
    assertEquals(WHO_READS_STATEMENTS, db.statements() - beforeWhoSecret, tag);
  }

  @Test
  void anEventThatMovesAThreadCostsOneReadOfThePositionWhateverTheLogHolds() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    channels.addMember(ada, channel.id(), bob);
    channels.addMember(ada, channel.id(), carol);
    for (var history : List.of(0, 40)) {
      var tag = "after " + history + " earlier threads";
      for (var i = 0; i < history; i++) {
        threads.createThread(
            ada, channel.id(), "h" + i, "T", "text", ThreadStore.Visibility.CHANNEL, List.of());
      }

      var beforeCreate = db.statements();
      var secret =
          threads
              .createThread(
                  ada,
                  channel.id(),
                  "s" + history,
                  "Secret",
                  "first",
                  ThreadStore.Visibility.RESTRICTED,
                  List.of())
              .value();
      assertEquals(CREATE_THREAD_STATEMENTS, db.statements() - beforeCreate, tag);

      var beforeRestricted = db.statements();
      threads.addParticipant(ada, secret.id(), bob);
      assertEquals(ADD_RESTRICTED_PARTICIPANT_STATEMENTS, db.statements() - beforeRestricted, tag);

      var open =
          threads
              .createThread(
                  ada,
                  channel.id(),
                  "o" + history,
                  "Open",
                  "first",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      var beforeOpen = db.statements();
      threads.addParticipant(ada, open.id(), carol);
      assertEquals(ADD_PARTICIPANT_STATEMENTS, db.statements() - beforeOpen, tag);
    }
  }

  @Test
  void crossChannelTasksRunningTerminalsAndMeSummaryPlansNeverScanOrTempSort() {
    var ch = channels.createChannel(ada, "c-shell", "shell").value();
    var th =
        threads
            .createThread(
                ada, ch.id(), "t-shell", "Shell", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();

    var allFirst = explain(TaskBoard.ALL_TASKS_FIRST_PAGE_SQL, 0L, ada, 51);
    assertTrue(allFirst.contains("idx_thread_tasks_global_board"), allFirst);
    assertFalse(allFirst.contains("SCAN"), allFirst);
    assertFalse(allFirst.contains("USE TEMP B-TREE"), allFirst);

    var allBefore = explain(TaskBoard.ALL_TASKS_BEFORE_PAGE_SQL, 0L, ada, 3L, 1_000L, th.id(), 51);
    assertTrue(allBefore.contains("idx_thread_tasks_global_board"), allBefore);
    assertFalse(allBefore.contains("SCAN"), allBefore);
    assertFalse(allBefore.contains("USE TEMP B-TREE"), allBefore);

    var mineFirst = explain(TaskBoard.MINE_TASKS_FIRST_PAGE_SQL, 0L, ada, 51);
    assertTrue(mineFirst.contains("idx_thread_tasks_global_board"), mineFirst);
    assertFalse(mineFirst.contains("SCAN"), mineFirst);
    assertFalse(mineFirst.contains("USE TEMP B-TREE"), mineFirst);

    var mineBefore =
        explain(TaskBoard.MINE_TASKS_BEFORE_PAGE_SQL, 0L, ada, 3L, 1_000L, th.id(), 51);
    assertTrue(mineBefore.contains("idx_thread_tasks_global_board"), mineBefore);
    assertFalse(mineBefore.contains("SCAN"), mineBefore);
    assertFalse(mineBefore.contains("USE TEMP B-TREE"), mineBefore);

    var openTasks = explain(TaskBoard.OPEN_COUNT_SQL, ada).replace("SCAN open_tasks", "");
    assertTrue(openTasks.contains("idx_thread_tasks_open_accountable"), openTasks);
    assertTrue(openTasks.contains("idx_thread_tasks_open_claimant"), openTasks);
    assertFalse(openTasks.contains("SCAN"), openTasks);
    assertFalse(openTasks.contains("USE TEMP B-TREE"), openTasks);
    assertFalse(openTasks.contains("AUTOMATIC"), openTasks);
    assertFalse(openTasks.contains("idx_threads_channel_activity"), openTasks);

    var running =
        explain(ThreadStore.RUNNING_THREADS_SQL, null, ada)
            .replace("SCAN active", "")
            .replace("SCAN catalog", "");
    assertTrue(running.contains("idx_thread_computers_up"), running);
    assertTrue(running.contains("idx_thread_turns_open"), running);
    assertFalse(running.contains("SCAN"), running);
    assertFalse(running.contains("USE TEMP B-TREE"), running);
    assertFalse(running.contains("AUTOMATIC"), running);
    assertFalse(running.contains("idx_threads_channel_activity"), running);

    var runningCount = explain(ThreadStore.RUNNING_COUNT_SQL, ada).replace("SCAN active", "");
    assertTrue(runningCount.contains("idx_thread_computers_up"), runningCount);
    assertTrue(runningCount.contains("idx_thread_turns_open"), runningCount);
    assertFalse(runningCount.contains("SCAN"), runningCount);
    assertFalse(runningCount.contains("USE TEMP B-TREE"), runningCount);
    assertFalse(runningCount.contains("AUTOMATIC"), runningCount);
    assertFalse(runningCount.contains("idx_threads_channel_activity"), runningCount);

    var summary =
        explain(ChannelStore.ME_SUMMARY_SQL, ada, Instant.EPOCH)
            .replace("SCAN CONSTANT ROW", "")
            .replace("SCAN catalog", "")
            .replace("SCAN open_tasks", "")
            .replace("SCAN active", "")
            .replace("SCAN unread_threads", "");
    assertTrue(summary.contains("idx_routine_runs_started"), summary);
    assertTrue(summary.contains("idx_threads_channel_activity"), summary);
    assertFalse(summary.contains("SCAN"), summary);
    assertFalse(summary.contains("USE TEMP B-TREE"), summary);
    assertFalse(summary.contains("AUTOMATIC"), summary);

    // Q1/Q2/Q4/Q5: cross-channel threads, running turns, and inbox needs_you never scan or
    // temp-sort
    for (var plan :
        List.of(
            explain(ActiveChannelThreads.ALL_UNREAD_FIRST_SQL, ada),
            explain(ActiveChannelThreads.ALL_UNREAD_BEFORE_SQL, ada, 1_000L, th.id()),
            explain(ActiveChannelThreads.ALL_OPEN_ASK_SQL, ada),
            explain(ActiveChannelThreads.ALL_TASK_NEEDS_SQL, ada),
            explain(ActiveChannelThreads.ALL_OPEN_TURN_SQL, ada),
            explain(ThreadStore.RUNNING_TURNS_THREADS_SQL, null, ada),
            explain(ThreadStore.RUNNING_TURNS_COUNT_SQL, ada),
            explain(InboxStore.NEEDS_YOU_FIRST_PAGE_SQL, ada, 51),
            explain(InboxStore.NEEDS_YOU_BEFORE_PAGE_SQL, ada, 1_000L, "i-1", 51),
            explain(InboxStore.NEEDS_YOU_FIRST_PAGE_CHANNEL_SQL, ada, ch.id(), 51))) {
      assertFalse(plan.contains("SCAN"), plan);
      assertFalse(plan.contains("USE TEMP B-TREE"), plan);
      assertFalse(plan.contains("AUTOMATIC"), plan);
    }
  }

  /** The plan of {@code sql}: never empty, so a check that it holds no scan is of a plan. */
  private String explain(String sql, Object... params) {
    var plan =
        String.join(
            "\n",
            db.query(
                "EXPLAIN QUERY PLAN " + sql, row -> Objects.toString(row.text(3), ""), params));
    assertFalse(plan.isEmpty(), sql);
    return plan.replace("SCAN s", "the page's own rows");
  }

  private long eventCount() {
    return db.queryOne("SELECT COUNT(*) FROM stream_events", row -> row.integer(0)).orElseThrow();
  }

  private long messageCount(String threadId) {
    return db.queryOne(
            "SELECT COUNT(*) FROM messages WHERE thread_id = ?", row -> row.integer(0), threadId)
        .orElseThrow();
  }

  private String threadSnapshot(String threadId) {
    return db.queryOne(
            "SELECT last_seq || '|' || last_author_id || '|' || last_text || '|' || activity"
                + " FROM threads WHERE id = ?",
            row -> row.text(0),
            threadId)
        .orElseThrow();
  }
}
