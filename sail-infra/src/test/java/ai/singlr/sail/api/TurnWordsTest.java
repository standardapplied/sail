/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

class TurnWordsTest {

  private static final String CREDENTIAL = "cred";

  private Sqlite db;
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
    var fdes = new FdeStore(db);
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
  void constructorValidatesIdsAndStaticFactoryWorks() {
    var threadId = Ids.newId().toString();
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    Gathering.Delay hold = d -> {};
    assertThrows(
        IllegalArgumentException.class,
        () -> new TurnWords(log, hub, clock::instant, hold, "not-uuid", "claude-code", "t1"));
    assertThrows(
        IllegalArgumentException.class,
        () -> new TurnWords(log, hub, clock::instant, hold, threadId, "bad/agent", "t1"));
    assertThrows(
        IllegalArgumentException.class,
        () -> new TurnWords(log, hub, clock::instant, hold, threadId, "claude-code", "bad turn"));

    var ch = channels.createChannel(ada, "c-of", "app").value();
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t-of", "Hi", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var stores = MessagingRouter.Stores.open(db, hub, clock);
    var conn = StreamHubTest.live(hub.open(stores.streamLog(), ada, CREDENTIAL, Optional.empty()));
    var words = TurnWords.of(stores, thread.id(), "claude-code", "turn-factory");
    words.say(null);
    words.say("");
    words.flush();

    assertFalse(conn.pending(), "null and empty say nothing");
    hub.unregister(conn);
  }

  @Test
  @Timeout(value = 10, unit = TimeUnit.SECONDS)
  void wordsArriveInIndexOrderMergedPerWindowAndNeverTouchStreamEvents() throws Exception {
    var ch = channels.createChannel(ada, "c1", "app").value();
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t1", "Work", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var conn = StreamHubTest.live(hub.open(log, ada, CREDENTIAL, Optional.empty()));

    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    var entered = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var words =
        new TurnWords(
            log,
            hub,
            clock::instant,
            duration -> {
              entered.countDown();
              release.await();
            },
            thread.id(),
            "claude-code",
            "turn-1");

    var eventsBefore = log.position();
    var changesOfferedBefore = hub.offered();
    var wordsOfferedBefore = hub.wordsOffered();

    words.say("Hel");
    assertTrue(entered.await(5, TimeUnit.SECONDS));
    clock.advance(Gathering.DELTA_WINDOW.minusMillis(10));
    words.say("lo");
    clock.advance(Gathering.DELTA_WINDOW);
    words.say(" world");
    words.flush();
    release.countDown();

    var frames = drainWords(conn);
    assertEquals(2, frames.size());
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "thread_id",
            thread.id(),
            "agent",
            "claude-code",
            "turn_id",
            "turn-1",
            "index",
            0,
            "text",
            "Hello"),
        frames.get(0));
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "thread_id",
            thread.id(),
            "agent",
            "claude-code",
            "turn_id",
            "turn-1",
            "index",
            1,
            "text",
            " world"),
        frames.get(1));

    assertEquals(eventsBefore, log.position(), "words never write to stream_events");
    assertEquals(changesOfferedBefore, hub.offered(), "words do not increment durable offered");
    assertEquals(wordsOfferedBefore + 2L, hub.wordsOffered());

    var reconnected = hub.open(log, ada, CREDENTIAL, Optional.of(Long.toString(eventsBefore)));
    assertFalse(StreamHubTest.live(reconnected).pending(), "reconnect replays no words");
    hub.unregister(conn);
    hub.unregister(reconnected.connection());
  }

  @Test
  @Timeout(value = 10, unit = TimeUnit.SECONDS)
  void slowReaderShedsWordsWithoutOverflowingOrLosingChanges() {
    var smallHub = new StreamHub(new StreamHub.Limits(4, 8, 8, 3));
    db.streamListener(smallHub);
    var smallLog = new StreamLog(db, smallHub);
    var smallChannels = new ChannelStore(db, smallLog);
    var smallThreads = new ThreadStore(db, smallLog);
    var smallMessages = new ThreadMessages(db, smallLog);

    var ch = smallChannels.createChannel(ada, "c-shed", "shed").value();
    var thread =
        smallThreads
            .createThread(
                ada, ch.id(), "t1", "Shed", "start", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var conn = StreamHubTest.live(smallHub.open(smallLog, ada, CREDENTIAL, Optional.empty()));

    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    var hold = new CountDownLatch(1);
    var words =
        new TurnWords(
            smallLog,
            smallHub,
            clock::instant,
            duration -> hold.await(),
            thread.id(),
            "claude-code",
            "turn-shed");

    for (var i = 0; i < 6; i++) {
      words.say("w" + i);
      words.flush();
    }
    smallMessages.postMessage(
        ada, thread.id(), "m2", "durable 1", ThreadMessages.ReplyWhen.NOW, List.of());
    smallMessages.postMessage(
        ada, thread.id(), "m3", "durable 2", ThreadMessages.ReplyWhen.NOW, List.of());

    var batch = StreamHubTest.next(conn).orElseThrow();
    assertEquals(5, batch.size(), "2 durable changes first, then the 3 retained words");
    assertEquals(StreamLog.EventType.MESSAGE_ADDED, batch.get(0).event().type());
    assertEquals(StreamLog.EventType.MESSAGE_ADDED, batch.get(1).event().type());
    assertEquals(
        List.of(0, 1, 2),
        List.of(indexOf(batch.get(2)), indexOf(batch.get(3)), indexOf(batch.get(4))));

    words.say("after-drain");
    words.flush();
    var nextBatch = StreamHubTest.next(conn).orElseThrow();
    assertEquals(1, nextBatch.size());
    assertEquals(
        6,
        indexOf(nextBatch.getFirst()),
        "connection stayed healthy after shedding and sees the hole in indexes (3..5 dropped)");

    hold.countDown();
    smallHub.unregister(conn);
  }

  @Test
  @Timeout(value = 10, unit = TimeUnit.SECONDS)
  void wordsRespectChannelAndRestrictedScopeAndPurgeOnRemoval() {
    var ch1 = channels.createChannel(ada, "c1", "one").value();
    channels.addMember(ada, ch1.id(), bob);
    var ch2 = channels.createChannel(carol, "c2", "two").value();
    var open =
        threads
            .createThread(
                ada, ch1.id(), "t-open", "Open", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var secret =
        threads
            .createThread(
                ada,
                ch1.id(),
                "t-sec",
                "Secret",
                "shh",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    var adaConn = StreamHubTest.live(hub.open(log, ada, CREDENTIAL, Optional.empty()));
    var bobConn = StreamHubTest.live(hub.open(log, bob, CREDENTIAL, Optional.empty()));
    var carolConn = StreamHubTest.live(hub.open(log, carol, CREDENTIAL, Optional.empty()));

    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    var hold = new CountDownLatch(1);
    var secretWords =
        new TurnWords(
            log,
            hub,
            clock::instant,
            duration -> hold.await(),
            secret.id(),
            "claude-code",
            "turn-sec");
    var openWords =
        new TurnWords(
            log,
            hub,
            clock::instant,
            duration -> hold.await(),
            open.id(),
            "claude-code",
            "turn-open");

    secretWords.say("private-0");
    secretWords.flush();
    assertEquals(1, drainWords(adaConn).size());
    assertFalse(bobConn.pending(), "non-participant of restricted thread gets no words");
    assertFalse(carolConn.pending(), "member of another channel gets no words");

    threads.addParticipant(ada, secret.id(), bob);
    drainAll(adaConn);
    drainAll(bobConn);

    secretWords.say("private-1");
    secretWords.flush();
    assertEquals(
        List.of("private-1"),
        drainWords(bobConn).stream().map(frame -> frame.get("text")).toList(),
        "a person added to a restricted thread is sent its words from then on");
    drainAll(adaConn);

    secretWords.say("private-2-queued");
    secretWords.flush();
    threads.removeParticipant(ada, secret.id(), bob);
    secretWords.say("private-3-after");
    secretWords.flush();

    var bobAfterThreadRemove = drainAll(bobConn);
    assertEquals(
        List.of(StreamLog.EventType.THREAD_REMOVED, StreamLog.EventType.COUNTS_CHANGED),
        bobAfterThreadRemove.stream().map(d -> d.event().type()).toList());
    assertEquals(2, drainWords(adaConn).size());

    openWords.say("open-queued");
    openWords.flush();
    channels.removeMember(ada, ch1.id(), bob);
    openWords.say("open-after");
    openWords.flush();

    var bobAfterChannelRemove = drainAll(bobConn);
    assertEquals(
        List.of(StreamLog.EventType.CHANNEL_REMOVED, StreamLog.EventType.COUNTS_CHANGED),
        bobAfterChannelRemove.stream().map(d -> d.event().type()).toList());
    assertEquals(2, drainWords(adaConn).size());
    assertFalse(carolConn.pending(), "other channel " + ch2.id() + " received nothing");

    hold.countDown();
    hub.unregister(adaConn);
    hub.unregister(bobConn);
    hub.unregister(carolConn);
  }

  @Test
  @Timeout(value = 10, unit = TimeUnit.SECONDS)
  void noFrameIsLongerThanWordsTextMaxAndAMissingThreadSendsNothing() {
    var ch = channels.createChannel(ada, "c-mem", "mem").value();
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t1", "Mem", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var conn = StreamHubTest.live(hub.open(log, ada, CREDENTIAL, Optional.empty()));

    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    var hold = new CountDownLatch(1);
    var words =
        new TurnWords(
            log,
            hub,
            clock::instant,
            duration -> hold.await(),
            thread.id(),
            "claude-code",
            "turn-mem");

    var chunk = "a".repeat(5_000);
    for (var i = 0; i < 10; i++) {
      words.say(chunk);
    }
    words.flush();

    var frames = drainWords(conn);
    assertEquals(
        List.of(15_000, 15_000, 15_000, 5_000),
        frames.stream().map(frame -> frame.get("text").toString().length()).toList(),
        "50,000 characters said in one window leave in frames none longer than WORDS_TEXT_MAX");
    assertEquals(List.of(0, 1, 2, 3), frames.stream().map(frame -> frame.get("index")).toList());

    var pair = "\uD83D\uDE00";
    var long1 = "b".repeat(MessagingLimits.WORDS_TEXT_MAX - 1) + pair + "c".repeat(20_000);
    words.say(long1);
    words.flush();
    var cut = drainWords(conn).stream().map(frame -> frame.get("text").toString()).toList();
    assertEquals(
        List.of(
            "b".repeat(MessagingLimits.WORDS_TEXT_MAX - 1),
            pair + "c".repeat(MessagingLimits.WORDS_TEXT_MAX - 2),
            "c".repeat(20_000 - (MessagingLimits.WORDS_TEXT_MAX - 2))),
        cut,
        "one fragment longer than WORDS_TEXT_MAX is cut into frames, never inside a pair");

    var ghost =
        new TurnWords(
            log,
            hub,
            clock::instant,
            duration -> hold.await(),
            Ids.newId().toString(),
            "claude-code",
            "turn-ghost");
    var offeredBefore = hub.wordsOffered();
    ghost.say("invisible");
    ghost.flush();
    assertEquals(offeredBefore, hub.wordsOffered());
    assertFalse(conn.pending());

    hold.countDown();
    hub.unregister(conn);
  }

  @Test
  @Timeout(value = 10, unit = TimeUnit.SECONDS)
  void wordsQueuedDuringCatchUpArriveAfterReplay() {
    var start = log.position();
    var ch = channels.createChannel(ada, "c-catchup", "catchup").value();
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t1", "Catchup", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    threadMessages.postMessage(
        ada, thread.id(), "m2", "second", ThreadMessages.ReplyWhen.NOW, List.of());

    var conn = hub.open(log, ada, CREDENTIAL, Optional.of(Long.toString(start))).connection();
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    var hold = new CountDownLatch(1);
    var words =
        new TurnWords(
            log,
            hub,
            clock::instant,
            duration -> hold.await(),
            thread.id(),
            "claude-code",
            "turn-cu");
    words.say("during-catchup");
    words.flush();

    var replayBatch = StreamHubTest.next(conn).orElseThrow();
    assertEquals(
        List.of(
            Long.toString(start + 1),
            Long.toString(start + 2),
            Long.toString(start + 3),
            Long.toString(start + 4),
            "live " + (start + 4)),
        StreamHubTest.heardIn(replayBatch),
        "the replay delivers only durable changes, and ends");
    var liveBatch = StreamHubTest.next(conn).orElseThrow();
    assertEquals(1, liveBatch.size());
    assertEquals("during-catchup", parseWords(liveBatch.getFirst()).get("text"));

    hold.countDown();
    hub.unregister(conn);
  }

  @Test
  void soFarTracksEmittedWordsUpToAgentTextMaxAndAppliesParagraphRule() {
    var ch = channels.createChannel(ada, "c-sofar", "sofar").value();
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t1", "SoFar", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    var hold = new CountDownLatch(1);
    var words =
        new TurnWords(
            log,
            hub,
            clock::instant,
            duration -> hold.await(),
            thread.id(),
            "claude-code",
            "turn-sf");
    assertEquals(new TurnWords.SoFar("", 0L), words.soFar());

    words.say("", true);
    words.say("First", true);
    words.say(" part", false);
    words.say("Second", true);
    words.flush();

    var mid = words.soFar();
    assertEquals("First part\n\nSecond", mid.words());
    assertEquals(1L, mid.nextIndex());

    var big = "x".repeat(MessagingLimits.WORDS_TEXT_MAX);
    for (var i = 0; i < 15; i++) {
      words.say(big);
      words.flush();
    }
    var capped = words.soFar();
    assertEquals(MessagingLimits.AGENT_TEXT_MAX, capped.words().length());
    hold.countDown();
  }

  /**
   * A turn's words over {@code stores} whose window ends at once: for a test of what leaves, not of
   * the window, with no clock read and nothing waited for.
   */
  static TurnWords unwindowed(MessagingRouter.Stores stores, String threadId, String turnId) {
    return new TurnWords(
        stores.streamLog(),
        stores.hub(),
        () -> Instant.EPOCH,
        duration -> {},
        threadId,
        "claude-code",
        turnId);
  }

  private static List<StreamConnection.Delivery> drainAll(StreamConnection conn) {
    var all = new ArrayList<StreamConnection.Delivery>();
    while (conn.pending()) {
      all.addAll(StreamHubTest.next(conn).orElseThrow());
    }
    return all;
  }

  private static List<Map<String, Object>> drainWords(StreamConnection conn) {
    return drainAll(conn).stream()
        .filter(delivery -> delivery.event() == null)
        .map(TurnWordsTest::parseWords)
        .toList();
  }

  private static int indexOf(StreamConnection.Delivery delivery) {
    return ((Number) parseWords(delivery).get("index")).intValue();
  }

  static Map<String, Object> parseWords(StreamConnection.Delivery delivery) {
    var raw = new String(delivery.frame(), StandardCharsets.UTF_8);
    assertTrue(raw.startsWith("event: words\ndata: "), raw);
    assertFalse(raw.contains("\nid: "), "words frame must carry no id line: " + raw);
    var json = raw.substring("event: words\ndata: ".length()).strip();
    return YamlUtil.parseMap(json);
  }
}
