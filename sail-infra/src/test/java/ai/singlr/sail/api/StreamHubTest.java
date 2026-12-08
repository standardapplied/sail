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
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.stream.LongStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

class StreamHubTest {

  private static final long OPEN_STATEMENTS = 5L;
  private static final long POST_MESSAGE_STATEMENTS = 9L;

  private Sqlite db;
  private FdeStore fdes;
  private StreamHub hub;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private String ada;
  private String bob;
  private String carol;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    hub = new StreamHub(StreamHub.Limits.DEFAULT);
    log = new StreamLog(db, hub);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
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
            .createThread(ada, target.id(), "t1", "Open", "first", ThreadStore.Visibility.CHANNEL)
            .value();
    var secret =
        threads
            .createThread(
                ada, target.id(), "t2", "Secret", "first", ThreadStore.Visibility.RESTRICTED)
            .value();
    threads.addParticipant(ada, secret.id(), bob);

    var otherConns = new ArrayList<StreamConnection>();
    for (var i = 0; i < 500; i++) {
      var person = fdes.add("o" + i, "Other " + i, null, "member").id();
      channels.addMember(carol, other.id(), person);
      otherConns.add(hub.open(log, person, Optional.empty()).connection());
    }
    var targetConns =
        List.of(
            hub.open(log, ada, Optional.empty()).connection(),
            hub.open(log, ada, Optional.empty()).connection(),
            hub.open(log, bob, Optional.empty()).connection());

    var offeredBefore = hub.offered();
    var stmtsBeforeOpen = db.statements();
    threads.postMessage(ada, open.id(), "m-open", "hello open", ThreadStore.ReplyWhen.NOW);
    assertEquals(POST_MESSAGE_STATEMENTS, db.statements() - stmtsBeforeOpen);
    assertEquals(
        3L, hub.offered() - offeredBefore, "fan-out touches only this channel's 3 streams");

    var offeredBeforeSecret = hub.offered();
    var stmtsBeforeSecret = db.statements();
    threads.postMessage(ada, secret.id(), "m-sec", "hello secret", ThreadStore.ReplyWhen.NOW);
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
                  threads.postMessage(
                      ada, open.id(), "m-abort", "abort", ThreadStore.ReplyWhen.NOW);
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
    threads.postMessage(ada, open.id(), "r1", "one", ThreadStore.ReplyWhen.NOW);
    threads.postMessage(ada, open.id(), "r2", "two", ThreadStore.ReplyWhen.NOW);
    threads.postMessage(ada, open.id(), "r3", "three", ThreadStore.ReplyWhen.NOW);
    var pos = log.position();

    var beforeReconnect = db.statements();
    var reconnected = hub.open(log, bob, Optional.of(Long.toString(pos - 3L)));
    var batch = reconnected.connection().next().orElseThrow();
    var reconnectStmts = db.statements() - beforeReconnect;
    assertEquals(
        OPEN_STATEMENTS + 2L, reconnectStmts, "the open, one page, and the floor asked again");
    assertEquals(List.of(pos - 2L, pos - 1L, pos), seqsOf(batch));
    hub.unregister(reconnected.connection());
  }

  @Test
  void liveAndCatchUpDeliveryEnforceScopeAndPurgeQueuedEventsOnRemoval() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    var adaDev1 = hub.open(log, ada, Optional.empty()).connection();
    var adaDev2 = hub.open(log, ada, Optional.empty()).connection();
    var bobDev = hub.open(log, bob, Optional.empty()).connection();
    var carolDev = hub.open(log, carol, Optional.empty()).connection();

    channels.addMember(ada, ch.id(), bob);
    assertEquals(
        List.of(StreamLog.EventType.CHANNEL_ADDED, StreamLog.EventType.MEMBER_ADDED),
        drainTypes(bobDev));
    assertEquals(List.of(StreamLog.EventType.MEMBER_ADDED), drainTypes(adaDev1));
    assertEquals(List.of(StreamLog.EventType.MEMBER_ADDED), drainTypes(adaDev2));
    assertFalse(carolDev.pending());

    var open =
        threads
            .createThread(ada, ch.id(), "t-open", "Open", "hello", ThreadStore.Visibility.CHANNEL)
            .value();
    assertEquals(
        List.of(StreamLog.EventType.THREAD_ADDED, StreamLog.EventType.MESSAGE_ADDED),
        drainTypes(bobDev));
    drainTypes(adaDev1);
    drainTypes(adaDev2);

    threads.readThread(bob, open.id(), 1L);
    assertEquals(List.of(StreamLog.EventType.THREAD_READ), drainTypes(bobDev));
    assertFalse(adaDev1.pending(), "thread.read goes only to the reader's devices");

    var secret =
        threads
            .createThread(
                ada, ch.id(), "t-sec", "Secret", "top secret", ThreadStore.Visibility.RESTRICTED)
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
        List.of(StreamLog.EventType.THREAD_CHANGED, StreamLog.EventType.THREAD_ADDED),
        drainTypes(bobDev));
    assertEquals(List.of(StreamLog.EventType.THREAD_CHANGED), drainTypes(adaDev1));
    drainTypes(adaDev2);

    threads.postMessage(
        ada, secret.id(), "s-queued", "queued before remove", ThreadStore.ReplyWhen.NOW);
    threads.removeParticipant(ada, secret.id(), bob);
    threads.postMessage(ada, secret.id(), "s-after", "after remove", ThreadStore.ReplyWhen.NOW);

    assertEquals(
        List.of(StreamLog.EventType.THREAD_REMOVED),
        drainTypes(bobDev),
        "queued events of the restricted thread are purged; only thread.removed arrives and nothing after");
    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.MESSAGE_ADDED),
        drainTypes(adaDev1));
    drainTypes(adaDev2);

    threads.postMessage(
        ada, open.id(), "c-queued", "queued before channel remove", ThreadStore.ReplyWhen.NOW);
    channels.removeMember(ada, ch.id(), bob);
    threads.postMessage(
        ada, open.id(), "c-after", "after channel remove", ThreadStore.ReplyWhen.NOW);

    assertEquals(
        List.of(StreamLog.EventType.CHANNEL_REMOVED),
        drainTypes(bobDev),
        "queued events of the channel are purged; only channel.removed arrives and nothing after");

    channels.addMember(ada, ch.id(), bob);
    drainTypes(bobDev);
    threads.postMessage(
        ada, open.id(), "c-leave-q", "queued before leave", ThreadStore.ReplyWhen.NOW);
    channels.removeMember(bob, ch.id(), bob);
    threads.postMessage(ada, open.id(), "c-leave-a", "after leave", ThreadStore.ReplyWhen.NOW);
    assertEquals(
        List.of(StreamLog.EventType.CHANNEL_REMOVED),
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
  void singleThreadedJoinDeliversEveryVisibleSeqOnceAcrossPagesAndLiveCommits() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    var thread =
        threads
            .createThread(ada, ch.id(), "t1", "Join", "first", ThreadStore.Visibility.CHANNEL)
            .value();

    for (var i = 0; i < MessagingLimits.STREAM_PAGE + 50; i++) {
      threads.postMessage(ada, thread.id(), "pre-" + i, "pre " + i, ThreadStore.ReplyWhen.NOW);
    }

    var opened = hub.open(log, ada, Optional.of("0"));
    var conn = opened.connection();
    var seen = new ArrayList<Long>();

    threads.postMessage(ada, thread.id(), "live-before-p1", "live 1", ThreadStore.ReplyWhen.NOW);
    seen.addAll(seqsOf(conn.next().orElseThrow()));

    threads.postMessage(ada, thread.id(), "live-between", "live 2", ThreadStore.ReplyWhen.NOW);
    seen.addAll(seqsOf(conn.next().orElseThrow()));

    threads.postMessage(ada, thread.id(), "live-after-p2", "live 3", ThreadStore.ReplyWhen.NOW);
    while (conn.pending()) {
      seen.addAll(seqsOf(conn.next().orElseThrow()));
    }

    var lastSeq = log.position();
    assertEquals(LongStream.rangeClosed(1L, lastSeq).boxed().toList(), seen);
    hub.unregister(conn);
  }

  @Test
  void connectionLimitsAndCursorParsingEnforceBounds() {
    assertThrows(IllegalArgumentException.class, () -> new StreamHub.Limits(0, 1, 1));
    assertThrows(IllegalArgumentException.class, () -> new StreamHub.Limits(1, 0, 1));
    assertThrows(IllegalArgumentException.class, () -> new StreamHub.Limits(1, 1, 0));

    assertEquals(-1L, StreamHub.parseCursor(null));
    assertEquals(-1L, StreamHub.parseCursor(""));
    assertEquals(-1L, StreamHub.parseCursor("-1"));
    assertEquals(-1L, StreamHub.parseCursor("1.5"));
    assertEquals(-1L, StreamHub.parseCursor("abc"));
    assertEquals(-1L, StreamHub.parseCursor("99999999999999999999"));
    assertEquals(0L, StreamHub.parseCursor("0"));
    assertEquals(42L, StreamHub.parseCursor("42"));

    var smallHub = new StreamHub(new StreamHub.Limits(2, 3, 2));
    var smallLog = new StreamLog(db, smallHub);
    var c1 = smallHub.open(smallLog, ada, Optional.empty()).connection();
    var c2 = smallHub.open(smallLog, ada, Optional.empty()).connection();
    assertEquals(
        "Too many open streams for this person (limit 2).",
        assertThrows(ApiException.class, () -> smallHub.open(smallLog, ada, Optional.empty()))
            .getMessage());

    var c3 = smallHub.open(smallLog, bob, Optional.empty()).connection();
    assertEquals(
        "Too many open streams on this server (limit 3).",
        assertThrows(ApiException.class, () -> smallHub.open(smallLog, carol, Optional.empty()))
            .getMessage());

    smallHub.unregister(c1);
    smallHub.unregister(c1);
    assertFalse(c1.pending());
    assertEquals(Optional.empty(), c1.next());
    assertFalse(c1.offer(StreamConnection.Delivery.HEARTBEAT));

    var c4 = smallHub.open(smallLog, carol, Optional.empty()).connection();
    smallHub.unregister(c2);
    smallHub.unregister(c3);
    smallHub.unregister(c4);
    assertEquals(0, smallHub.personIndexSize());
    assertEquals(0, smallHub.channelIndexSize());
  }

  @Test
  void heartbeatSkipsFullQueueAndOverflowDetachesIndexesWhileHoldingSlotUntilUnregister() {
    var smallHub = new StreamHub(new StreamHub.Limits(2, 2, 2));
    var smallLog = new StreamLog(db, smallHub);
    var smallChannels = new ChannelStore(db, smallLog);
    var smallThreads = new ThreadStore(db, smallLog);
    var ch = smallChannels.createChannel(ada, "c-small", "small").value();
    smallChannels.addMember(ada, ch.id(), bob);
    var thread =
        smallThreads
            .createThread(ada, ch.id(), "t1", "Small", "hi", ThreadStore.Visibility.CHANNEL)
            .value();

    var slow = smallHub.open(smallLog, ada, Optional.empty()).connection();
    var fast = smallHub.open(smallLog, bob, Optional.empty()).connection();

    smallHub.heartbeat();
    assertTrue(slow.pending());
    var hbBatch = slow.next().orElseThrow();
    assertEquals(1, hbBatch.size());
    assertEquals(": keepalive\n\n", new String(hbBatch.getFirst().frame(), StandardCharsets.UTF_8));
    assertEquals(1, fast.next().orElseThrow().size());

    smallThreads.postMessage(ada, thread.id(), "q1", "one", ThreadStore.ReplyWhen.NOW);
    smallThreads.postMessage(ada, thread.id(), "q2", "two", ThreadStore.ReplyWhen.NOW);
    smallHub.heartbeat();
    assertEquals(
        2,
        slow.next().orElseThrow().size(),
        "heartbeat is skipped when the queue is full and does not cause overflow");
    assertEquals(2, fast.next().orElseThrow().size());

    smallThreads.postMessage(ada, thread.id(), "o1", "one", ThreadStore.ReplyWhen.NOW);
    smallThreads.postMessage(ada, thread.id(), "o2", "two", ThreadStore.ReplyWhen.NOW);
    assertEquals(2, fast.next().orElseThrow().size());
    smallThreads.postMessage(ada, thread.id(), "o3", "overflow", ThreadStore.ReplyWhen.NOW);
    assertEquals(1, fast.next().orElseThrow().size());
    assertFalse(slow.pending());
    assertEquals(Optional.empty(), slow.next());
    assertFalse(slow.offer(StreamConnection.Delivery.HEARTBEAT));
    assertEquals(
        "Too many open streams on this server (limit 2).",
        assertThrows(ApiException.class, () -> smallHub.open(smallLog, carol, Optional.empty()))
            .getMessage(),
        "overflow drops fan-out indexes but holds the slot until unregister");

    var offeredAfterSlowOverflow = smallHub.offered();
    smallThreads.postMessage(ada, thread.id(), "o4", "only fast", ThreadStore.ReplyWhen.NOW);
    assertEquals(
        1L,
        smallHub.offered() - offeredAfterSlowOverflow,
        "overflowed connection leaves fan-out indexes immediately and is not offered again");
    assertEquals(1, fast.next().orElseThrow().size());

    smallThreads.postMessage(ada, thread.id(), "f1", "one", ThreadStore.ReplyWhen.NOW);
    smallThreads.postMessage(ada, thread.id(), "f2", "two", ThreadStore.ReplyWhen.NOW);
    smallThreads.postMessage(ada, thread.id(), "f3", "overflow fast", ThreadStore.ReplyWhen.NOW);
    assertEquals(0, smallHub.channelIndexSize(), "last overflowed connection removes channel set");
    assertEquals(0, smallHub.personIndexSize(), "last overflowed connection removes person set");

    var offeredAfterAllOverflow = smallHub.offered();
    smallThreads.postMessage(ada, thread.id(), "o5", "nobody", ThreadStore.ReplyWhen.NOW);
    assertEquals(0L, smallHub.offered() - offeredAfterAllOverflow);

    smallHub.unregister(slow);
    smallHub.unregister(fast);
  }

  @Test
  @Timeout(value = 10, unit = TimeUnit.SECONDS)
  void interruptAndHubCloseEndWaitersCleanly() throws Exception {
    var smallHub = new StreamHub(new StreamHub.Limits(2, 3, 2));
    var smallLog = new StreamLog(db, smallHub);
    var waiting = smallHub.open(smallLog, bob, Optional.empty()).connection();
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

    var beforeClose = smallHub.open(smallLog, ada, Optional.empty()).connection();
    smallHub.close();
    assertEquals(Optional.empty(), beforeClose.next());
    var afterClose = smallHub.open(smallLog, ada, Optional.empty()).connection();
    assertEquals(Optional.empty(), afterClose.next());
    smallHub.unregister(beforeClose);
    smallHub.unregister(afterClose);
  }

  @Test
  void replayAcrossEmptyPagesReturnsOneEmptyBatchPerPage() {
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
    assertEquals(MessagingLimits.STREAM_PAGE * 3L, log.position());

    var bobConn = hub.open(log, bob, Optional.of("0")).connection();
    for (var page = 0; page < 3; page++) {
      assertTrue(bobConn.pending(), "replay page " + page + " is still pending");
      assertEquals(Optional.of(List.of()), bobConn.next());
    }
    assertFalse(bobConn.pending(), "pending becomes false once all replay pages have been read");
    hub.unregister(bobConn);
  }

  @Test
  void aTrimThatPassesAReplaysCursorBetweenItsPagesEndsTheReplayInAReset() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    var thread =
        threads
            .createThread(ada, ch.id(), "t1", "Trim", "first", ThreadStore.Visibility.CHANNEL)
            .value();
    for (var i = 0; i < MessagingLimits.STREAM_PAGE + 50; i++) {
      threads.postMessage(ada, thread.id(), "pre-" + i, "pre " + i, ThreadStore.ReplyWhen.NOW);
    }
    var position = log.position();
    var conn = hub.open(log, ada, Optional.of("0")).connection();

    var firstPage = conn.next().orElseThrow();
    assertEquals(
        LongStream.rangeClosed(1L, MessagingLimits.STREAM_PAGE).boxed().toList(),
        seqsOf(firstPage));
    assertEquals(MessagingLimits.STREAM_PAGE + 53, log.trim(Instant.parse("2100-01-01T00:00:00Z")));
    threads.postMessage(ada, thread.id(), "live", "live", ThreadStore.ReplyWhen.NOW);

    var reset = conn.next().orElseThrow();
    assertEquals(1, reset.size());
    assertEquals(
        "event: reset\ndata: {\"schema_version\": 1, \"scope\": \"all\", \"cursor\": "
            + position
            + "}\n\n",
        new String(reset.getFirst().frame(), StandardCharsets.UTF_8));
    assertEquals(List.of(position + 1), seqsOf(conn.next().orElseThrow()));
    assertEquals(false, conn.pending());
    hub.unregister(conn);
  }

  private static List<StreamLog.EventType> drainTypes(StreamConnection conn) {
    var types = new ArrayList<StreamLog.EventType>();
    while (conn.pending()) {
      for (var delivery : conn.next().orElseThrow()) {
        if (delivery.event() != null) {
          types.add(delivery.event().type());
        }
      }
    }
    return types;
  }

  private static List<Long> seqsOf(List<StreamConnection.Delivery> batch) {
    return batch.stream().map(d -> d.event().seq()).toList();
  }
}
