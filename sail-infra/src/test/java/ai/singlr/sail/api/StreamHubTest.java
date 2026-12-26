/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.stream.LongStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

class StreamHubTest {

  private static final long OPEN_STATEMENTS = 5L;
  private static final long POST_MESSAGE_STATEMENTS = 14L;

  private static final String CREDENTIAL = "credential";
  private static final Duration WAIT = Duration.ofSeconds(10);

  /**
   * What {@code connection.next()} answers, waited for at most {@link #WAIT}. A connection that is
   * open with nothing to deliver holds {@code next()} for as long as it stays open, so a test that
   * expects it ended fails here instead of waiting for the build's own limit.
   */
  static Optional<List<StreamConnection.Delivery>> next(StreamConnection connection) {
    if (connection.pending()) {
      return connection.next();
    }
    var answer = new CompletableFuture<Optional<List<StreamConnection.Delivery>>>();
    var waiting = Thread.ofVirtual().start(() -> answer.complete(connection.next()));
    try {
      return answer.get(WAIT.toSeconds(), TimeUnit.SECONDS);
    } catch (TimeoutException e) {
      waiting.interrupt();
      throw new AssertionError(
          "The connection neither ended nor had anything to deliver within "
              + WAIT.toSeconds()
              + " s: it was never closed.",
          e);
    } catch (InterruptedException | ExecutionException e) {
      throw new AssertionError(e);
    }
  }

  private Sqlite db;
  private FdeStore fdes;
  private StreamHub hub;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private String ada;
  private String bob;
  private String carol;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    hub = new StreamHub(StreamHub.Limits.DEFAULT);
    db.streamListener(hub);
    log = new StreamLog(db, hub);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    carol = fdes.add("carol", "Carol", "carol@example.com", "member").id();
  }

  @AfterEach
  void tearDown() {
    hub.close();
    db.close();
  }

  @Test
  void countedCeilingsHoldForReconnectFanOutAndPostsWithHubListening() {
    var target = channels.createChannel(ada, "c-target", "target").value();
    channels.addMember(ada, target.id(), bob);
    var other = channels.createChannel(carol, "c-other", "other").value();
    var open =
        threads
            .createThread(
                ada, target.id(), "t1", "Open", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var secret =
        threads
            .createThread(
                ada,
                target.id(),
                "t2",
                "Secret",
                "first",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    threads.addParticipant(ada, secret.id(), bob);

    var otherConns = new ArrayList<StreamConnection>();
    for (var i = 0; i < 500; i++) {
      var person = fdes.add("o" + i, "Other " + i, null, "member").id();
      channels.addMember(carol, other.id(), person);
      otherConns.add(live(hub.open(log, person, CREDENTIAL, Optional.empty())));
    }
    var targetConns =
        List.of(
            live(hub.open(log, ada, CREDENTIAL, Optional.empty())),
            live(hub.open(log, ada, CREDENTIAL, Optional.empty())),
            live(hub.open(log, bob, CREDENTIAL, Optional.empty())));

    var offeredBefore = hub.offered();
    var stmtsBeforeOpen = db.statements();
    threadMessages.postMessage(
        ada, open.id(), "m-open", "hello open", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(POST_MESSAGE_STATEMENTS, db.statements() - stmtsBeforeOpen);
    assertEquals(
        3L, hub.offered() - offeredBefore, "fan-out touches only this channel's 3 streams");

    var offeredBeforeSecret = hub.offered();
    var stmtsBeforeSecret = db.statements();
    threadMessages.postMessage(
        ada, secret.id(), "m-sec", "hello secret", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(POST_MESSAGE_STATEMENTS, db.statements() - stmtsBeforeSecret);
    assertEquals(
        3L,
        hub.offered() - offeredBeforeSecret,
        "restricted thread fans out only to its participants' 3 connections");

    var offeredBeforeRollback = hub.offered();
    assertThrows(
        IllegalStateException.class,
        () ->
            db.transaction(
                () -> {
                  threadMessages.postMessage(
                      ada, open.id(), "m-abort", "abort", ThreadMessages.ReplyWhen.NOW, List.of());
                  throw new IllegalStateException("rollback");
                }));
    assertEquals(offeredBeforeRollback, hub.offered(), "rolled-back write publishes nothing");

    for (var conn : otherConns) {
      hub.unregister(conn);
    }
    for (var conn : targetConns) {
      hub.unregister(conn);
    }
    assertEquals(0, hub.channelIndexSize(), "empty channel sets are removed");
    assertEquals(0, hub.personIndexSize(), "empty person sets are removed");

    var at = DateTimeUtils.now();
    db.transaction(
        () -> {
          for (var i = 0; i < 2_500; i++) {
            db.execute(
                "INSERT INTO stream_events (channel_id, thread_id, person_id, type, payload, at)"
                    + " VALUES (?, ?, NULL, ?, ?, ?)",
                other.id(),
                null,
                StreamLog.EventType.MEMBER_CHANGED.wire(),
                "{\"type\":\"member.changed\"}",
                at);
          }
        });
    threadMessages.postMessage(
        ada, open.id(), "r1", "one", ThreadMessages.ReplyWhen.NOW, List.of());
    threadMessages.postMessage(
        ada, open.id(), "r2", "two", ThreadMessages.ReplyWhen.NOW, List.of());
    threadMessages.postMessage(
        ada, open.id(), "r3", "three", ThreadMessages.ReplyWhen.NOW, List.of());
    var pos = log.position();

    var beforeReconnect = db.statements();
    var reconnected = hub.open(log, bob, CREDENTIAL, Optional.of(Long.toString(pos - 3L)));
    var batch = next(reconnected.connection()).orElseThrow();
    var reconnectStmts = db.statements() - beforeReconnect;
    assertEquals(
        OPEN_STATEMENTS + 2L, reconnectStmts, "the open, one page, and the floor asked again");
    assertEquals(List.of(pos - 2L, pos - 1L, pos), seqsOf(batch));
    hub.unregister(reconnected.connection());
  }

  @Test
  void liveAndCatchUpDeliveryEnforceScopeAndPurgeQueuedEventsOnRemoval() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    var adaDev1 = live(hub.open(log, ada, CREDENTIAL, Optional.empty()));
    var adaDev2 = live(hub.open(log, ada, CREDENTIAL, Optional.empty()));
    var bobDev = live(hub.open(log, bob, CREDENTIAL, Optional.empty()));
    var carolDev = live(hub.open(log, carol, CREDENTIAL, Optional.empty()));

    channels.addMember(ada, ch.id(), bob);
    assertEquals(
        List.of(StreamLog.EventType.CHANNEL_ADDED, StreamLog.EventType.MEMBER_ADDED),
        drainTypes(bobDev));
    assertEquals(List.of(StreamLog.EventType.MEMBER_ADDED), drainTypes(adaDev1));
    assertEquals(List.of(StreamLog.EventType.MEMBER_ADDED), drainTypes(adaDev2));
    assertFalse(carolDev.pending());

    var open =
        threads
            .createThread(
                ada, ch.id(), "t-open", "Open", "hello", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    assertEquals(
        List.of(
            StreamLog.EventType.THREAD_ADDED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.COUNTS_CHANGED),
        drainTypes(bobDev));
    drainTypes(adaDev1);
    drainTypes(adaDev2);

    channels.readThread(bob, open.id(), 1L);
    assertEquals(
        List.of(StreamLog.EventType.THREAD_READ, StreamLog.EventType.COUNTS_CHANGED),
        drainTypes(bobDev));
    assertFalse(adaDev1.pending(), "thread.read goes only to the reader's devices");

    var secret =
        threads
            .createThread(
                ada,
                ch.id(),
                "t-sec",
                "Secret",
                "top secret",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    assertEquals(
        List.of(StreamLog.EventType.THREAD_ADDED, StreamLog.EventType.MESSAGE_ADDED),
        drainTypes(adaDev1));
    assertEquals(
        List.of(StreamLog.EventType.THREAD_ADDED, StreamLog.EventType.MESSAGE_ADDED),
        drainTypes(adaDev2));
    assertFalse(bobDev.pending(), "non-participant never receives restricted thread events");

    threads.addParticipant(ada, secret.id(), bob);
    assertEquals(
        List.of(
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.THREAD_ADDED,
            StreamLog.EventType.COUNTS_CHANGED),
        drainTypes(bobDev));
    assertEquals(List.of(StreamLog.EventType.THREAD_CHANGED), drainTypes(adaDev1));
    drainTypes(adaDev2);

    threadMessages.postMessage(
        ada,
        secret.id(),
        "s-queued",
        "queued before remove",
        ThreadMessages.ReplyWhen.NOW,
        List.of());
    threads.removeParticipant(ada, secret.id(), bob);
    threadMessages.postMessage(
        ada, secret.id(), "s-after", "after remove", ThreadMessages.ReplyWhen.NOW, List.of());

    assertEquals(
        List.of(StreamLog.EventType.THREAD_REMOVED, StreamLog.EventType.COUNTS_CHANGED),
        drainTypes(bobDev),
        "queued events of the restricted thread are purged; only thread.removed and personal"
            + " counts.changed arrive and nothing after");
    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.MESSAGE_ADDED),
        drainTypes(adaDev1));
    drainTypes(adaDev2);

    threadMessages.postMessage(
        ada,
        open.id(),
        "c-queued",
        "queued before channel remove",
        ThreadMessages.ReplyWhen.NOW,
        List.of());
    channels.removeMember(ada, ch.id(), bob);
    threadMessages.postMessage(
        ada, open.id(), "c-after", "after channel remove", ThreadMessages.ReplyWhen.NOW, List.of());

    assertEquals(
        List.of(
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.CHANNEL_REMOVED,
            StreamLog.EventType.COUNTS_CHANGED),
        drainTypes(bobDev),
        "queued events of the channel are purged; only personal counts.changed and channel.removed"
            + " arrive and nothing after");

    channels.addMember(ada, ch.id(), bob);
    drainTypes(bobDev);
    threadMessages.postMessage(
        ada,
        open.id(),
        "c-leave-q",
        "queued before leave",
        ThreadMessages.ReplyWhen.NOW,
        List.of());
    channels.removeMember(bob, ch.id(), bob);
    threadMessages.postMessage(
        ada, open.id(), "c-leave-a", "after leave", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(
        List.of(
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.CHANNEL_REMOVED,
            StreamLog.EventType.COUNTS_CHANGED),
        drainTypes(bobDev),
        "leaving a channel purges queued events of that channel too");

    hub.unregister(adaDev1);
    hub.unregister(adaDev2);
    hub.unregister(bobDev);
    hub.unregister(carolDev);
    assertEquals(0, hub.channelIndexSize());
    assertEquals(0, hub.personIndexSize());
  }

  @Test
  void anInboxItemGoneBeforeItsPersonLosesTheScopeIsStillToldWhenTheRestIsPurged() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    channels.addMember(ada, ch.id(), bob);
    var secret =
        threads
            .createThread(
                ada,
                ch.id(),
                "t-sec",
                "Secret",
                "hush",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    threads.addParticipant(ada, secret.id(), bob);
    var open =
        threads
            .createThread(
                ada, ch.id(), "t-open", "Open", "hello", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var bobDev = live(hub.open(log, bob, CREDENTIAL, Optional.empty()));
    for (var thread : List.of(secret, open)) {
      threadMessages.postMessage(
          ada, thread.id(), "m-" + thread.id(), "Bob?", ThreadMessages.ReplyWhen.NOW, List.of(bob));
    }
    drainTypes(bobDev);

    channels.readThread(bob, secret.id(), 2L);
    threads.removeParticipant(ada, secret.id(), bob);
    assertEquals(
        List.of(
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.THREAD_REMOVED),
        drainTypes(bobDev),
        "the thread's own read is purged with it, the personal inbox and counts frames before it"
            + " are not");

    channels.readThread(bob, open.id(), 2L);
    channels.removeMember(ada, ch.id(), bob);
    assertEquals(
        List.of(
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.CHANNEL_REMOVED),
        drainTypes(bobDev),
        "so is the channel's");
    hub.unregister(bobDev);
  }

  @Test
  void aReplayReadAfterItsReaderJoinedARestrictedThreadSendsWhatTheOpenStreamDid() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    channels.addMember(ada, ch.id(), bob);
    var before = Optional.of(Long.toString(log.position()));
    var secret =
        threads
            .createThread(
                ada, ch.id(), "t1", "Secret", "one", ThreadStore.Visibility.RESTRICTED, List.of())
            .value();
    var open = hub.open(log, bob, CREDENTIAL, before).connection();
    var replayedLate = hub.open(log, bob, CREDENTIAL, before).connection();
    assertEquals(List.of(), drainTypes(open), "bob takes no part yet");

    threadMessages.postMessage(
        ada, secret.id(), "m2", "two", ThreadMessages.ReplyWhen.NOW, List.of());
    threads.addParticipant(ada, secret.id(), bob);
    threadMessages.postMessage(
        ada, secret.id(), "m3", "three", ThreadMessages.ReplyWhen.NOW, List.of());

    var sent =
        List.of(
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.THREAD_ADDED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.MESSAGE_ADDED);
    assertEquals(sent, drainTypes(open));
    assertEquals(
        sent,
        drainTypes(replayedLate),
        "a replay read after bob joined sends no message of before he did: the first without the"
            + " second would leave a hole");
    var reconnected = hub.open(log, bob, CREDENTIAL, before).connection();
    assertEquals(sent, drainTypes(reconnected));
    for (var conn : List.of(open, replayedLate, reconnected)) {
      hub.unregister(conn);
    }
  }

  @Test
  void aReplayEndsInOneLiveFrameAfterEverySeqItReplayedAndBeforeEveryLiveOne() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t1", "Join", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();

    for (var i = 0; i < MessagingLimits.STREAM_PAGE + 50; i++) {
      threadMessages.postMessage(
          ada, thread.id(), "pre-" + i, "pre " + i, ThreadMessages.ReplyWhen.NOW, List.of());
    }

    var atOpen = log.position();
    var offeredAtOpen = hub.offered();
    var opened = hub.open(log, ada, CREDENTIAL, Optional.of("0"));
    var conn = opened.connection();
    assertEquals(0L, opened.cursor());
    var heard = new ArrayList<String>();

    threadMessages.postMessage(
        ada, thread.id(), "live-before-p1", "live 1", ThreadMessages.ReplyWhen.NOW, List.of());
    heard.addAll(heardIn(next(conn).orElseThrow()));
    assertEquals(MessagingLimits.STREAM_PAGE, heard.size(), "the first page, and no live frame");

    threadMessages.postMessage(
        ada, thread.id(), "live-between", "live 2", ThreadMessages.ReplyWhen.NOW, List.of());
    heard.addAll(heardIn(next(conn).orElseThrow()));
    assertEquals("live " + atOpen, heard.getLast(), "the last page ends in the live frame");

    threadMessages.postMessage(
        ada, thread.id(), "live-after-p2", "live 3", ThreadMessages.ReplyWhen.NOW, List.of());
    while (conn.pending()) {
      heard.addAll(heardIn(next(conn).orElseThrow()));
    }

    var expected = new ArrayList<String>();
    LongStream.rangeClosed(1L, atOpen).forEach(seq -> expected.add(Long.toString(seq)));
    expected.add("live " + atOpen);
    LongStream.rangeClosed(atOpen + 1L, log.position())
        .forEach(seq -> expected.add(Long.toString(seq)));
    assertEquals(expected, heard);
    assertEquals(3L, hub.offered() - offeredAtOpen, "only what came after the open was offered");
    hub.unregister(conn);
  }

  @Test
  void anOpenWithNothingToReplayIsToldItIsLiveAtOnceAndOnce() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    var position = log.position();
    var statements = db.statements();
    var conn = hub.open(log, ada, CREDENTIAL, Optional.of(Long.toString(position))).connection();

    assertTrue(conn.pending(), "the live frame is owed");
    assertEquals(List.of("live " + position), heardIn(next(conn).orElseThrow()));
    assertEquals(OPEN_STATEMENTS, db.statements() - statements, "the open, and no read after it");
    assertFalse(conn.pending());

    channels.addMember(ada, ch.id(), bob);
    assertEquals(
        List.of(Long.toString(position + 2L)),
        heardIn(next(conn).orElseThrow()),
        "what came after is live, and no second live frame");
    hub.unregister(conn);
  }

  @Test
  void aCursorThatIsRefusedEndsInAResetAndNoLiveFrame() {
    channels.createChannel(ada, "c1", "app");
    var position = log.position();
    var conn = hub.open(log, ada, CREDENTIAL, Optional.of("999999")).connection();

    assertEquals(List.of("reset " + position), heardIn(next(conn).orElseThrow()));
    assertFalse(conn.pending());
    hub.unregister(conn);
  }

  /** The connection of an open that had nothing to replay, told so and nothing else. */
  static StreamConnection live(StreamHub.Opened opened) {
    assertEquals(
        List.of("live " + opened.cursor()), heardIn(opened.connection().next().orElseThrow()));
    return opened.connection();
  }

  /**
   * What a batch says, in its order: a change by its seq, and {@code live} or {@code reset} with
   * the cursor it carries.
   */
  static List<String> heardIn(List<StreamConnection.Delivery> batch) {
    return batch.stream()
        .map(
            delivery ->
                delivery.event() != null
                    ? Long.toString(delivery.event().seq())
                    : control(delivery, "live").or(() -> control(delivery, "reset")).orElseThrow())
        .toList();
  }

  /** The cursor of the {@code live} frame {@code delivery} is, when it is one. */
  static Optional<Long> liveCursor(StreamConnection.Delivery delivery) {
    return control(delivery, "live").map(said -> Long.parseLong(said.substring("live ".length())));
  }

  private static Optional<String> control(StreamConnection.Delivery delivery, String name) {
    var raw = new String(delivery.frame(), StandardCharsets.UTF_8);
    var opening = "event: " + name + "\ndata: ";
    if (delivery.event() != null || !raw.startsWith(opening)) {
      return Optional.empty();
    }
    var data = YamlUtil.parseMap(raw.substring(opening.length()).strip());
    assertEquals(1, data.get("schema_version"), raw);
    return Optional.of(name + " " + data.get("cursor"));
  }

  @Test
  void connectionLimitsAndCursorParsingEnforceBounds() {
    assertThrows(IllegalArgumentException.class, () -> new StreamHub.Limits(0, 1, 1, 1));
    assertThrows(IllegalArgumentException.class, () -> new StreamHub.Limits(1, 0, 1, 1));
    assertThrows(IllegalArgumentException.class, () -> new StreamHub.Limits(1, 1, 0, 1));
    assertThrows(IllegalArgumentException.class, () -> new StreamHub.Limits(1, 1, 1, 0));

    assertEquals(-1L, StreamHub.parseCursor(null));
    assertEquals(-1L, StreamHub.parseCursor(""));
    assertEquals(-1L, StreamHub.parseCursor("-1"));
    assertEquals(-1L, StreamHub.parseCursor("1.5"));
    assertEquals(-1L, StreamHub.parseCursor("abc"));
    assertEquals(-1L, StreamHub.parseCursor("99999999999999999999"));
    assertEquals(0L, StreamHub.parseCursor("0"));
    assertEquals(42L, StreamHub.parseCursor("42"));

    var smallHub = new StreamHub(new StreamHub.Limits(2, 3, 2, 4));
    var smallLog = new StreamLog(db, smallHub);
    var c1 = live(smallHub.open(smallLog, ada, CREDENTIAL, Optional.empty()));
    var c2 = live(smallHub.open(smallLog, ada, CREDENTIAL, Optional.empty()));
    assertEquals(
        "Too many open streams for this person (limit 2).",
        assertThrows(
                ApiException.class,
                () -> smallHub.open(smallLog, ada, CREDENTIAL, Optional.empty()))
            .getMessage());

    var c3 = live(smallHub.open(smallLog, bob, CREDENTIAL, Optional.empty()));
    assertEquals(
        "Too many open streams on this server (limit 3).",
        assertThrows(
                ApiException.class,
                () -> smallHub.open(smallLog, carol, CREDENTIAL, Optional.empty()))
            .getMessage());

    smallHub.unregister(c1);
    smallHub.unregister(c1);
    assertFalse(c1.pending());
    assertEquals(Optional.empty(), next(c1));
    assertFalse(c1.offer(StreamConnection.Delivery.HEARTBEAT));
    c1.offerWords("c", "t", StreamConnection.Delivery.HEARTBEAT);
    assertFalse(c1.pending());

    var c4 = live(smallHub.open(smallLog, carol, CREDENTIAL, Optional.empty()));
    smallHub.unregister(c2);
    smallHub.unregister(c3);
    smallHub.unregister(c4);
    assertEquals(0, smallHub.personIndexSize());
    assertEquals(0, smallHub.channelIndexSize());
  }

  @Test
  void heartbeatSkipsFullQueueAndOverflowDetachesIndexesWhileHoldingSlotUntilUnregister() {
    var smallHub = new StreamHub(new StreamHub.Limits(2, 2, 2, 4));
    var smallLog = new StreamLog(db, smallHub);
    var smallChannels = new ChannelStore(db, smallLog);
    var smallThreads = new ThreadStore(db, smallLog);
    var smallMessages = new ThreadMessages(db, smallLog);
    var ch = smallChannels.createChannel(ada, "c-small", "small").value();
    smallChannels.addMember(ada, ch.id(), bob);
    var thread =
        smallThreads
            .createThread(
                ada, ch.id(), "t1", "Small", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();

    var slow = live(smallHub.open(smallLog, ada, CREDENTIAL, Optional.empty()));
    var fast = live(smallHub.open(smallLog, bob, CREDENTIAL, Optional.empty()));

    smallHub.heartbeat();
    assertTrue(slow.pending());
    var hbBatch = next(slow).orElseThrow();
    assertEquals(1, hbBatch.size());
    assertEquals(": keepalive\n\n", new String(hbBatch.getFirst().frame(), StandardCharsets.UTF_8));
    assertEquals(1, next(fast).orElseThrow().size());

    smallMessages.postMessage(
        ada, thread.id(), "q1", "one", ThreadMessages.ReplyWhen.NOW, List.of());
    smallMessages.postMessage(
        ada, thread.id(), "q2", "two", ThreadMessages.ReplyWhen.NOW, List.of());
    smallHub.heartbeat();
    assertEquals(
        2,
        next(slow).orElseThrow().size(),
        "heartbeat is skipped when the queue is full and does not cause overflow");
    assertEquals(2, next(fast).orElseThrow().size());

    smallMessages.postMessage(
        ada, thread.id(), "o1", "one", ThreadMessages.ReplyWhen.NOW, List.of());
    smallMessages.postMessage(
        ada, thread.id(), "o2", "two", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(2, next(fast).orElseThrow().size());
    smallMessages.postMessage(
        ada, thread.id(), "o3", "overflow", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(1, next(fast).orElseThrow().size());
    assertFalse(slow.pending());
    assertEquals(Optional.empty(), next(slow));
    assertFalse(slow.offer(StreamConnection.Delivery.HEARTBEAT));
    slow.offerWords(ch.id(), thread.id(), StreamConnection.Delivery.HEARTBEAT);
    assertFalse(slow.pending());
    assertEquals(
        "Too many open streams on this server (limit 2).",
        assertThrows(
                ApiException.class,
                () -> smallHub.open(smallLog, carol, CREDENTIAL, Optional.empty()))
            .getMessage(),
        "overflow drops fan-out indexes but holds the slot until unregister");

    var offeredAfterSlowOverflow = smallHub.offered();
    smallMessages.postMessage(
        ada, thread.id(), "o4", "only fast", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(
        1L,
        smallHub.offered() - offeredAfterSlowOverflow,
        "overflowed connection leaves fan-out indexes immediately and is not offered again");
    assertEquals(1, next(fast).orElseThrow().size());

    smallMessages.postMessage(
        ada, thread.id(), "f1", "one", ThreadMessages.ReplyWhen.NOW, List.of());
    smallMessages.postMessage(
        ada, thread.id(), "f2", "two", ThreadMessages.ReplyWhen.NOW, List.of());
    smallMessages.postMessage(
        ada, thread.id(), "f3", "overflow fast", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(0, smallHub.channelIndexSize(), "last overflowed connection removes channel set");
    assertEquals(0, smallHub.personIndexSize(), "last overflowed connection removes person set");

    var offeredAfterAllOverflow = smallHub.offered();
    smallMessages.postMessage(
        ada, thread.id(), "o5", "nobody", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(0L, smallHub.offered() - offeredAfterAllOverflow);

    smallHub.unregister(slow);
    smallHub.unregister(fast);
  }

  @Test
  @Timeout(value = 10, unit = TimeUnit.SECONDS)
  void interruptAndHubCloseEndWaitersCleanly() throws Exception {
    var smallHub = new StreamHub(new StreamHub.Limits(2, 3, 2, 4));
    var smallLog = new StreamLog(db, smallHub);
    var waiting = live(smallHub.open(smallLog, bob, CREDENTIAL, Optional.empty()));
    assertFalse(waiting.pending());

    var done = new CountDownLatch(1);
    var interrupted = new AtomicBoolean();
    var result = new AtomicReference<Optional<List<StreamConnection.Delivery>>>();
    Thread.ofVirtual()
        .start(
            () -> {
              try {
                Thread.currentThread().interrupt();
                result.set(waiting.next());
                interrupted.set(Thread.currentThread().isInterrupted());
              } finally {
                done.countDown();
              }
            });
    assertTrue(done.await(5, TimeUnit.SECONDS));
    assertEquals(Optional.empty(), result.get());
    assertTrue(interrupted.get());
    smallHub.unregister(waiting);

    var beforeClose = live(smallHub.open(smallLog, ada, CREDENTIAL, Optional.empty()));
    smallHub.close();
    assertEquals(Optional.empty(), next(beforeClose));
    var afterClose = smallHub.open(smallLog, ada, CREDENTIAL, Optional.empty()).connection();
    assertEquals(Optional.empty(), next(afterClose));
    smallHub.unregister(beforeClose);
    smallHub.unregister(afterClose);
  }

  @Test
  void aPersonRemovedFromTheRosterLosesTheirStreamsBeforeAnythingLaterIsOffered() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    channels.addMember(ada, ch.id(), bob);
    channels.addMember(ada, ch.id(), carol);
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t1", "Work", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var adaConn = live(hub.open(log, ada, "ada-phone", Optional.empty()));
    var carolConn = live(hub.open(log, carol, "carol-phone", Optional.empty()));
    var bobPhone = live(hub.open(log, bob, "bob-phone", Optional.empty()));
    var bobLaptop = live(hub.open(log, bob, "bob-laptop", Optional.empty()));
    threadMessages.postMessage(
        ada, thread.id(), "m1", "before", ThreadMessages.ReplyWhen.NOW, List.of());
    assertTrue(bobPhone.pending(), "a message committed before the removal is queued for bob");
    assertEquals(1, next(adaConn).orElseThrow().size());
    assertEquals(1, next(carolConn).orElseThrow().size());

    var offeredBefore = hub.offered();
    fdes.remove(bob);
    threadMessages.postMessage(
        ada, thread.id(), "m2", "after", ThreadMessages.ReplyWhen.NOW, List.of());

    assertEquals(
        6L,
        hub.offered() - offeredBefore,
        "member.changed, person.changed and the later message are offered to ada and carol alone");
    for (var removed : List.of(bobPhone, bobLaptop)) {
      assertFalse(removed.pending(), "what was queued for a removed person is dropped");
      assertEquals(Optional.empty(), next(removed));
    }
    for (var remaining : List.of(adaConn, carolConn)) {
      var batch = next(remaining).orElseThrow();
      assertEquals(
          List.of(
              StreamLog.EventType.MEMBER_CHANGED,
              StreamLog.EventType.PERSON_CHANGED,
              StreamLog.EventType.MESSAGE_ADDED),
          batch.stream().map(delivery -> delivery.event().type()).toList());
      var member = (Map<?, ?>) YamlUtil.parseMap(batch.getFirst().event().payload()).get("object");
      assertEquals(bob, member.get("id"));
      assertEquals("Bob", member.get("name"));
      assertEquals(true, member.get("left"));
    }
    assertEquals(2, hub.personIndexSize(), "bob is out of the indexes");
    assertEquals(2, hub.credentialIndexSize(), "and so are the credentials that opened his");
    for (var conn : List.of(adaConn, carolConn, bobPhone, bobLaptop)) {
      hub.unregister(conn);
    }
    assertEquals(0, hub.personIndexSize());
    assertEquals(0, hub.channelIndexSize());
  }

  @Test
  void aRevokedCredentialEndsOnlyTheStreamsItOpened() {
    var tokens = new TokenStore(db);
    var sessions = new AuthSessionStore(db);
    var token = tokens.create("tok-bob", "member", bob, null).token();
    var session = sessions.create(bob, Duration.ofHours(1)).token();
    var ch = channels.createChannel(ada, "c1", "app").value();
    channels.addMember(ada, ch.id(), bob);
    var byToken = live(hub.open(log, bob, Secrets.hash(token), Optional.empty()));
    var byTokenToo = live(hub.open(log, bob, Secrets.hash(token), Optional.empty()));
    var bySession = live(hub.open(log, bob, Secrets.hash(session), Optional.empty()));
    var adaConn = live(hub.open(log, ada, CREDENTIAL, Optional.empty()));

    tokens.revoke("tok-bob");
    channels.addMember(ada, ch.id(), carol);

    assertEquals(Optional.empty(), next(byToken));
    assertEquals(Optional.empty(), next(byTokenToo));
    assertEquals(1, next(bySession).orElseThrow().size(), "bob's session is still his");
    assertEquals(1, next(adaConn).orElseThrow().size());

    sessions.revoke(session);
    channels.removeMember(ada, ch.id(), carol);

    assertEquals(Optional.empty(), next(bySession));
    assertEquals(1, next(adaConn).orElseThrow().size());
    assertEquals(1, hub.credentialIndexSize(), "an ended credential is out of the index");
    for (var conn : List.of(byToken, byTokenToo, bySession, adaConn)) {
      hub.unregister(conn);
    }
    assertEquals(0, hub.personIndexSize());
    assertEquals(0, hub.credentialIndexSize(), "empty credential sets are removed");
  }

  @Test
  void aRemovalOrARevokeThatRolledBackClosesNothing() {
    var tokens = new TokenStore(db);
    var token = tokens.create("tok-bob", "member", bob, null).token();
    var ch = channels.createChannel(ada, "c1", "app").value();
    channels.addMember(ada, ch.id(), bob);
    var bobConn = live(hub.open(log, bob, Secrets.hash(token), Optional.empty()));
    var adaConn = live(hub.open(log, ada, CREDENTIAL, Optional.empty()));

    assertThrows(
        IllegalStateException.class,
        () ->
            db.transaction(
                () -> {
                  tokens.revoke("tok-bob");
                  fdes.remove(bob);
                  throw new IllegalStateException("rollback");
                }));
    assertFalse(adaConn.pending(), "no member.changed of a removal that never happened");
    channels.addMember(ada, ch.id(), carol);

    assertEquals(1, next(bobConn).orElseThrow().size(), "bob's stream is still open");
    assertEquals(1, next(adaConn).orElseThrow().size());
    hub.unregister(bobConn);
    hub.unregister(adaConn);
  }

  @Test
  void aReplayThatHoldsNothingForItsReaderIsOneEmptyBatchAPageAndStillEndsInTheLiveFrame() {
    var start = log.position();
    var ch = channels.createChannel(ada, "c1", "app").value();
    var at = DateTimeUtils.now();
    db.transaction(
        () -> {
          for (var i = 0; i < MessagingLimits.STREAM_PAGE * 3 - 1; i++) {
            db.execute(
                "INSERT INTO stream_events (channel_id, thread_id, person_id, type, payload, at)"
                    + " VALUES (?, NULL, NULL, ?, '{}', ?)",
                ch.id(),
                StreamLog.EventType.MEMBER_CHANGED.wire(),
                at);
          }
        });
    assertEquals(start + MessagingLimits.STREAM_PAGE * 3L, log.position());

    var bobConn = hub.open(log, bob, CREDENTIAL, Optional.of(Long.toString(start))).connection();
    for (var page = 0; page < 2; page++) {
      assertTrue(bobConn.pending(), "replay page " + page + " is still pending");
      assertEquals(Optional.of(List.of()), next(bobConn));
    }
    assertTrue(bobConn.pending(), "the last page is still pending");
    assertEquals(
        List.of("live " + (start + MessagingLimits.STREAM_PAGE * 3L)),
        heardIn(next(bobConn).orElseThrow()),
        "1,500 positions of a channel bob is not in: nothing to send, and the replay still ends");
    assertFalse(bobConn.pending(), "pending becomes false once the replay has ended");
    hub.unregister(bobConn);
  }

  @Test
  void aTrimThatPassesAReplaysCursorBetweenItsPagesEndsTheReplayInAReset() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t1", "Trim", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    for (var i = 0; i < MessagingLimits.STREAM_PAGE + 50; i++) {
      threadMessages.postMessage(
          ada, thread.id(), "pre-" + i, "pre " + i, ThreadMessages.ReplyWhen.NOW, List.of());
    }
    var position = log.position();
    var conn = hub.open(log, ada, CREDENTIAL, Optional.of("0")).connection();

    var firstPage = next(conn).orElseThrow();
    assertEquals(
        LongStream.rangeClosed(1L, MessagingLimits.STREAM_PAGE).boxed().toList(),
        seqsOf(firstPage));
    assertEquals(MessagingLimits.STREAM_PAGE + 56, log.trim(Instant.parse("2100-01-01T00:00:00Z")));
    threadMessages.postMessage(
        ada, thread.id(), "live", "live", ThreadMessages.ReplyWhen.NOW, List.of());

    var reset = next(conn).orElseThrow();
    assertEquals(1, reset.size());
    assertEquals(
        "event: reset\ndata: {\"schema_version\": 1, \"scope\": \"all\", \"cursor\": "
            + position
            + "}\n\n",
        new String(reset.getFirst().frame(), StandardCharsets.UTF_8));
    assertEquals(List.of(position + 1), seqsOf(next(conn).orElseThrow()));
    assertEquals(false, conn.pending());
    hub.unregister(conn);
  }

  @Test
  void companyEventsReachEveryoneWhilePersonOnlyRunnerEventsReachOnlyTheirOwner() {
    var admin = fdes.add("admin", "Admin", "admin@example.com", "admin").id();
    var runners = new RunnerStore(db, log, InstantSource.system());
    var adaConn = live(hub.open(log, ada, CREDENTIAL, Optional.empty()));
    var bobConn = live(hub.open(log, bob, CREDENTIAL, Optional.empty()));
    var adminConn = live(hub.open(log, admin, CREDENTIAL, Optional.empty()));

    var cloud =
        runners.enroll("hetzner-1", RunnerStore.Kind.CLOUD_INCUS, null, 16, admin).value().runner();
    var mac =
        runners.enroll("ada-mac", RunnerStore.Kind.PERSONAL_MAC, ada, 4, ada).value().runner();

    assertEquals(
        List.of(StreamLog.EventType.RUNNER_CHANGED, StreamLog.EventType.RUNNER_CHANGED),
        drainTypes(adaConn));
    assertEquals(List.of(StreamLog.EventType.RUNNER_CHANGED), drainTypes(bobConn));
    assertEquals(List.of(StreamLog.EventType.RUNNER_CHANGED), drainTypes(adminConn));

    runners.revoke(mac.id());
    assertEquals(List.of(StreamLog.EventType.RUNNER_REMOVED), drainTypes(adaConn));
    assertFalse(bobConn.pending(), "bob never sees ada's personal_mac removal");
    assertFalse(adminConn.pending(), "admin never sees ada's personal_mac removal");

    runners.revoke(cloud.id());
    assertEquals(List.of(StreamLog.EventType.RUNNER_REMOVED), drainTypes(adaConn));
    assertEquals(List.of(StreamLog.EventType.RUNNER_REMOVED), drainTypes(bobConn));
    assertEquals(List.of(StreamLog.EventType.RUNNER_REMOVED), drainTypes(adminConn));

    // I5: server.changed reaches every connected person
    var beforeServer = log.position();
    new DatabaseCatalog(db).updateName("Standard Applied", log, InstantSource.system());
    assertEquals(List.of(StreamLog.EventType.SERVER_CHANGED), drainTypes(adaConn));
    assertEquals(List.of(StreamLog.EventType.SERVER_CHANGED), drainTypes(bobConn));
    assertEquals(List.of(StreamLog.EventType.SERVER_CHANGED), drainTypes(adminConn));
    assertEquals(
        List.of(StreamLog.EventType.SERVER_CHANGED),
        log.page(bob, beforeServer, log.position()).stream().map(StreamLog.Event::type).toList());

    // I6: terminal.sessions.changed reaches strictly its owner (never bob or admin), live & replay
    var ch = channels.createChannel(ada, "c-term-hub", "term").value();
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t-term-hub", "Term", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    drainTypes(adaConn);
    drainTypes(bobConn);
    drainTypes(adminConn);
    var beforeTerminal = log.position();
    new TerminalSessionTitleStore(db, log, InstantSource.system())
        .notifySessionsChanged(ada, thread.id());
    assertEquals(List.of(StreamLog.EventType.TERMINAL_SESSIONS_CHANGED), drainTypes(adaConn));
    assertFalse(bobConn.pending(), "bob never sees ada's terminal.sessions.changed");
    assertFalse(adminConn.pending(), "admin never sees ada's terminal.sessions.changed");
    assertEquals(
        List.of(StreamLog.EventType.TERMINAL_SESSIONS_CHANGED),
        log.page(ada, beforeTerminal, log.position()).stream().map(StreamLog.Event::type).toList());
    assertEquals(List.of(), log.page(bob, beforeTerminal, log.position()));
    assertEquals(List.of(), log.page(admin, beforeTerminal, log.position()));

    hub.unregister(adaConn);
    hub.unregister(bobConn);
    hub.unregister(adminConn);
  }

  @Test
  void burstExceedingQueueMaxDuringReplayCatchesUpFromLogWithoutDropping() {
    var smallHub = new StreamHub(new StreamHub.Limits(4, 4, 3, 4));
    var smallLog = new StreamLog(db, smallHub);
    var smallChannels = new ChannelStore(db, smallLog);
    var smallThreads = new ThreadStore(db, smallLog);
    var smallMessages = new ThreadMessages(db, smallLog);
    var ch = smallChannels.createChannel(ada, "c-catchup", "catchup").value();
    smallChannels.addMember(ada, ch.id(), bob);
    var thread =
        smallThreads
            .createThread(
                ada, ch.id(), "t1", "Burst", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var start = smallLog.position();

    // Case A: start == liveAt, burst > queueMax arrives before the first next() call.
    var zeroReplay = smallHub.open(smallLog, bob, CREDENTIAL, Optional.empty()).connection();
    for (var i = 0; i < 8; i++) {
      smallMessages.postMessage(
          ada, thread.id(), "a-" + i, "m" + i, ThreadMessages.ReplyWhen.NOW, List.of());
    }
    smallHub.words(
        StreamLog.Audience.thread(ch.id(), thread.id(), null),
        StreamConnection.Delivery.words(thread.id(), "claude-code", "t1", 0, "ignored"));
    smallHub.heartbeat();
    assertTrue(zeroReplay.pending(), "replay catch-up must not overflow the connection");

    var afterA = smallLog.position();
    var batchA = next(zeroReplay).orElseThrow();
    assertEquals(LongStream.rangeClosed(start + 1L, afterA).boxed().toList(), seqsOf(batchA));
    assertEquals(Optional.of(afterA), liveCursor(batchA.getLast()));

    smallMessages.postMessage(
        ada, thread.id(), "a-live", "live", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(List.of(afterA + 1L), seqsOf(next(zeroReplay).orElseThrow()));

    // Once live, exceeding queueMax still overflows and detaches immediately.
    for (var i = 0; i < 4; i++) {
      smallMessages.postMessage(
          ada, thread.id(), "a-ovf-" + i, "ovf", ThreadMessages.ReplyWhen.NOW, List.of());
    }
    assertFalse(zeroReplay.pending());
    assertEquals(Optional.empty(), next(zeroReplay));
    smallHub.unregister(zeroReplay);

    // Case B: start < liveAt, burst > queueMax arrives before initial replay finishes.
    var beforeMid = smallLog.position();
    var midReplay =
        smallHub.open(smallLog, bob, CREDENTIAL, Optional.of(Long.toString(start))).connection();
    for (var i = 0; i < 8; i++) {
      smallMessages.postMessage(
          ada, thread.id(), "b-" + i, "m" + i, ThreadMessages.ReplyWhen.NOW, List.of());
    }
    var afterMid = smallLog.position();
    var seenMid = new ArrayList<Long>();
    var firstMid = next(midReplay).orElseThrow();
    assertTrue(liveCursor(firstMid.getLast()).isEmpty(), "must not emit live before catch-up");
    seenMid.addAll(seqsOf(firstMid));
    var secondMid = next(midReplay).orElseThrow();
    assertEquals(Optional.of(afterMid), liveCursor(secondMid.getLast()));
    seenMid.addAll(seqsOf(secondMid));
    assertEquals(LongStream.rangeClosed(start + 1L, afterMid).boxed().toList(), seenMid);
    assertEquals(beforeMid, firstMid.getLast().event().seq());
    smallHub.unregister(midReplay);

    // Case C: refused cursor with burst > queueMax before first next() emits reset at new position.
    var refused =
        smallHub.open(smallLog, bob, CREDENTIAL, Optional.of("not-a-cursor")).connection();
    for (var i = 0; i < 8; i++) {
      smallMessages.postMessage(
          ada, thread.id(), "c-" + i, "m" + i, ThreadMessages.ReplyWhen.NOW, List.of());
    }
    var afterRefused = smallLog.position();
    var resetBatch = next(refused).orElseThrow();
    assertEquals(List.of("reset " + afterRefused), heardIn(resetBatch));
    smallMessages.postMessage(
        ada, thread.id(), "c-live", "live", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(List.of(afterRefused + 1L), seqsOf(next(refused).orElseThrow()));
    smallHub.unregister(refused);

    // Case D: personEnded during catch-up closes the connection immediately (both start == liveAt
    // via endReplayIfCaughtUp() -> ENDED and start < liveAt before replay pages).
    var endedAtLive = smallHub.open(smallLog, bob, CREDENTIAL, Optional.empty()).connection();
    var endedMidReplay =
        smallHub.open(smallLog, bob, CREDENTIAL, Optional.of(Long.toString(start))).connection();
    for (var i = 0; i < 8; i++) {
      smallMessages.postMessage(
          ada, thread.id(), "d-" + i, "m" + i, ThreadMessages.ReplyWhen.NOW, List.of());
    }
    smallHub.personEnded(bob);
    assertEquals(StreamConnection.ReplayStep.ENDED, endedAtLive.endReplayIfCaughtUp());
    assertEquals(Optional.empty(), next(endedAtLive));
    assertEquals(Optional.empty(), next(endedMidReplay));
    smallHub.unregister(endedAtLive);
    smallHub.unregister(endedMidReplay);

    // Case E: trim passing start during catch-up short-circuits directly to reset without paging.
    var trimStart = smallLog.position();
    var trimmed = smallHub.open(smallLog, bob, CREDENTIAL, Optional.empty()).connection();
    for (var i = 0; i < 8; i++) {
      smallMessages.postMessage(
          ada, thread.id(), "e-" + i, "m" + i, ThreadMessages.ReplyWhen.NOW, List.of());
    }
    var afterTrimBurst = smallLog.position();
    assertTrue(smallLog.trim(Instant.parse("2100-01-01T00:00:00Z")) > 0);
    assertTrue(smallLog.floor() > trimStart);
    assertEquals(List.of("reset " + afterTrimBurst), heardIn(next(trimmed).orElseThrow()));
    smallHub.unregister(trimmed);

    // Case F: exceeding MAX_CATCH_UPS rounds overflows cleanly and detaches from the hub.
    var beforeStalled = smallLog.position();
    smallMessages.postMessage(
        ada, thread.id(), "stalled-seed", "seed", ThreadMessages.ReplyWhen.NOW, List.of());
    var stalled =
        smallHub
            .open(smallLog, bob, CREDENTIAL, Optional.of(Long.toString(beforeStalled)))
            .connection();
    for (var round = 0; round < StreamConnection.MAX_CATCH_UPS; round++) {
      for (var i = 0; i < 4; i++) {
        smallMessages.postMessage(
            ada, thread.id(), "s-" + round + "-" + i, "m", ThreadMessages.ReplyWhen.NOW, List.of());
      }
      assertTrue(stalled.pending(), "catch-up round " + (round + 1) + " stays open");
      var page = next(stalled).orElseThrow();
      assertTrue(liveCursor(page.getLast()).isEmpty(), "still replaying after round " + round);
    }
    for (var i = 0; i < 4; i++) {
      smallMessages.postMessage(
          ada, thread.id(), "s-overflow-" + i, "m", ThreadMessages.ReplyWhen.NOW, List.of());
    }
    assertFalse(stalled.pending(), "exceeding MAX_CATCH_UPS overflows the slow consumer");
    assertEquals(0, smallHub.personIndexSize(), "overflowed consumer detached from hub");
    assertEquals(0, smallHub.channelIndexSize(), "overflowed consumer detached from channels");
    assertEquals(Optional.empty(), next(stalled));
    smallHub.unregister(stalled);
  }

  private static List<StreamLog.EventType> drainTypes(StreamConnection conn) {
    var types = new ArrayList<StreamLog.EventType>();
    while (conn.pending()) {
      for (var delivery : next(conn).orElseThrow()) {
        if (delivery.event() != null) {
          types.add(delivery.event().type());
        }
      }
    }
    return types;
  }

  private static List<Long> seqsOf(List<StreamConnection.Delivery> batch) {
    return batch.stream().filter(d -> d.event() != null).map(d -> d.event().seq()).toList();
  }
}
