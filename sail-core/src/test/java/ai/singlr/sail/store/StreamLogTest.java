/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.webauthn.RegisteredCredential;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.EnumSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class StreamLogTest {

  static final long OPEN_STATEMENTS = 5L;
  static final long PAGE_STATEMENTS = 1L;

  private Sqlite db;
  private FdeStore fdes;
  private List<Published> published;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private String ada;
  private String bob;
  private String carol;
  private Clock savedClock;

  private record Published(StreamLog.Event event, StreamLog.Audience audience) {}

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-12-08T10:00:00.000Z"), ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    published = new ArrayList<>();
    log = new StreamLog(db, (event, audience) -> published.add(new Published(event, audience)));
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    carol = fdes.add("carol", "Carol", "carol@example.com", "member").id();
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void openReadsPositionFloorAndActiveChannelsInsideOneReadSnapshot() {
    var inSnapshot = new AtomicBoolean();
    var empty =
        log.open(
            ada,
            opening -> {
              inSnapshot.set(db.inScope());
              return opening;
            });
    assertTrue(inSnapshot.get(), "register runs inside the read snapshot while the lock is held");
    assertFalse(db.inScope());
    assertEquals(new StreamLog.Opening(3L, 0L, List.of()), empty);

    var ch1 = channels.createChannel(ada, "c1", "alpha").value();
    var ch2 = channels.createChannel(ada, "c2", "beta").value();
    channels.addMember(ada, ch1.id(), bob);
    channels.addMember(ada, ch2.id(), bob);
    channels.removeMember(ada, ch1.id(), bob);

    var adaOpening = log.open(ada, opening -> opening);
    var expectedAdaChannels = Stream.of(ch1.id(), ch2.id()).sorted().toList();
    assertEquals(log.position(), adaOpening.position());
    assertEquals(0L, adaOpening.floor());
    assertEquals(expectedAdaChannels, adaOpening.channels());

    var bobOpening = log.open(bob, opening -> opening);
    assertEquals(log.position(), bobOpening.position());
    assertEquals(0L, bobOpening.floor());
    assertEquals(List.of(ch2.id()), bobOpening.channels());
  }

  @Test
  void trimDeletesInBoundedBatchesPreservesPositionAndMovesFloor() {
    var t0 = Instant.parse("2026-12-01T00:00:00Z");
    var t1 = Instant.parse("2026-12-08T00:00:00Z");
    DateTimeUtils.clock = Clock.fixed(t0, ZoneOffset.UTC);
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");

    db.transaction(
        () -> {
          for (var i = 0; i < MessagingLimits.STREAM_TRIM_BATCH + 250; i++) {
            log.append(
                StreamLog.Audience.channel(channel.id()),
                StreamLog.EventType.MEMBER_CHANGED,
                Map.of("id", ada),
                t0);
          }
          for (var i = 0; i < 5; i++) {
            log.append(
                StreamLog.Audience.channel(channel.id()),
                StreamLog.EventType.MEMBER_CHANGED,
                Map.of("id", ada),
                t1);
          }
        });

    var posBeforeTrim = log.position();
    var cutoff = Instant.parse("2026-12-05T00:00:00Z");

    assertEquals(MessagingLimits.STREAM_TRIM_BATCH, log.trim(cutoff));
    assertEquals(254, log.trim(cutoff));
    assertEquals(0, log.trim(cutoff));
    assertEquals(posBeforeTrim, log.position(), "position never moves on trim");

    var openingAfterPartial = log.open(ada, opening -> opening);
    assertEquals(posBeforeTrim, openingAfterPartial.position());
    assertEquals(posBeforeTrim - 5L, openingAfterPartial.floor());

    var futureCutoff = Instant.parse("2026-12-10T00:00:00Z");
    assertEquals(5, log.trim(futureCutoff));
    assertEquals(posBeforeTrim, log.position());

    var openingEmpty = log.open(ada, opening -> opening);
    assertEquals(posBeforeTrim, openingEmpty.position());
    assertEquals(posBeforeTrim, openingEmpty.floor());

    var nextSeq =
        db.transaction(
            () ->
                log.append(
                    StreamLog.Audience.channel(channel.id()),
                    StreamLog.EventType.MEMBER_CHANGED,
                    Map.of("id", ada),
                    t1));
    assertEquals(posBeforeTrim + 1L, nextSeq);
    var openingAfterNext = log.open(ada, opening -> opening);
    assertEquals(posBeforeTrim + 1L, openingAfterNext.position());
    assertEquals(posBeforeTrim, openingAfterNext.floor());
  }

  @Test
  void trimTakesAPrefixSoNoRowIsMissingAboveTheFloor() {
    var old = Instant.parse("2026-12-01T00:00:00Z");
    var recent = Instant.parse("2026-12-08T00:00:00Z");
    DateTimeUtils.clock = Clock.fixed(recent, ZoneOffset.UTC);
    var channel = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, channel.id(), "app");
    var stamps = List.of(old, recent, old, recent);
    var first = log.position() + 1;
    db.transaction(
        () ->
            stamps.forEach(
                at ->
                    log.append(
                        StreamLog.Audience.channel(channel.id()),
                        StreamLog.EventType.MEMBER_CHANGED,
                        Map.of("id", ada),
                        at)));

    assertEquals(0, log.trim(old), "nothing is older than the oldest stamp");
    assertEquals(0L, log.floor());

    var deleted = log.trim(Instant.parse("2026-12-05T00:00:00Z"));

    assertEquals(
        first + 2, deleted, "every row up to the newest old one, the recent rows below it");
    assertEquals(first + 2, log.floor());
    assertEquals(
        List.of(first + 3),
        log.page(ada, 0, log.position()).stream().map(StreamLog.Event::seq).toList());
  }

  @Test
  void pageEnforcesDeliveryRuleForAllEventTypesAndCurrentMembership() {
    var start = log.position();
    var ch = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, ch.id(), "app");
    channels.addMember(ada, ch.id(), bob);
    var openThread =
        threads
            .createThread(
                ada, ch.id(), "t-open", "Open", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var secret =
        threads
            .createThread(
                ada,
                ch.id(),
                "t-secret",
                "Secret",
                "shh",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    threadMessages.postMessage(
        ada, secret.id(), "m-s2", "still secret", ThreadMessages.ReplyWhen.NOW, List.of());
    threads.addParticipant(ada, secret.id(), bob);
    threadMessages.postMessage(
        bob, secret.id(), "m-s3", "bob replies", ThreadMessages.ReplyWhen.NOW, List.of());
    channels.readThread(bob, openThread.id(), 1L);
    threadMessages.postMessage(
        ada, openThread.id(), "m-o2", "more open", ThreadMessages.ReplyWhen.NOW, List.of());
    channels.readChannel(bob, ch.id(), ChannelStoreTest.position(db));
    threads.removeParticipant(ada, secret.id(), bob);

    var pos = log.position();

    var adaEvents = log.page(ada, start, pos);
    assertEquals(
        List.of(
            StreamLog.EventType.CHANNEL_ADDED,
            StreamLog.EventType.MEMBER_ADDED,
            StreamLog.EventType.THREAD_ADDED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.THREAD_ADDED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.THREAD_CHANGED),
        adaEvents.stream().map(StreamLog.Event::type).toList());

    var bobEvents = log.page(bob, start, pos);
    assertEquals(
        List.of(
            StreamLog.EventType.CHANNEL_ADDED,
            StreamLog.EventType.MEMBER_ADDED,
            StreamLog.EventType.THREAD_ADDED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.THREAD_READ,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.CHANNEL_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.THREAD_REMOVED),
        bobEvents.stream().map(StreamLog.Event::type).toList(),
        "bob sees no restricted thread rows once removed, only the targeted thread.removed");

    assertEquals(List.of(), log.page(carol, start, pos), "non-member sees nothing");

    channels.removeMember(ada, ch.id(), bob);
    var posAfterRemove = log.position();
    var bobAfterLeave = log.page(bob, start, posAfterRemove);
    assertEquals(
        List.of(
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.THREAD_REMOVED,
            StreamLog.EventType.CHANNEL_REMOVED),
        bobAfterLeave.stream().map(StreamLog.Event::type).toList(),
        "left member receives only their own targeted removals and personal counts");

    fdes.remove(ada);
    assertEquals(
        List.of(),
        log.page(ada, 0L, posAfterRemove),
        "person removed from the roster receives nothing on catch-up");
  }

  @Test
  void pageRejectsInvalidBoundsAndReturnsEmptyWhenSpanIsZero() {
    assertEquals(List.of(), log.page(ada, 5L, 5L));

    var beforeZeroSpan = db.statements();
    assertEquals(List.of(), log.page(ada, 5L, 5L));
    assertEquals(0L, db.statements() - beforeZeroSpan);

    assertEquals(
        "after must be at least 0.",
        assertThrows(IllegalArgumentException.class, () -> log.page(ada, -1L, 0L)).getMessage());
    assertEquals(
        "upTo must be at least after.",
        assertThrows(IllegalArgumentException.class, () -> log.page(ada, 5L, 4L)).getMessage());
    assertEquals(
        "Stream page span must not exceed " + MessagingLimits.STREAM_PAGE + ".",
        assertThrows(
                IllegalArgumentException.class,
                () -> log.page(ada, 0L, MessagingLimits.STREAM_PAGE + 1L))
            .getMessage());
  }

  @Test
  void listenerRunsAfterCommitInOrderWithExactAudiencesAndSkipsRollbacks() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, ch.id(), "app");
    assertEquals(1, published.size());
    assertEquals(StreamLog.EventType.CHANNEL_ADDED, published.getFirst().event().type());
    assertEquals(StreamLog.Audience.person(ch.id(), null, ada), published.getFirst().audience());

    published.clear();
    channels.addMember(ada, ch.id(), bob);
    assertEquals(
        List.of(StreamLog.EventType.CHANNEL_ADDED, StreamLog.EventType.MEMBER_ADDED),
        published.stream().map(item -> item.event().type()).toList());
    assertEquals(StreamLog.Audience.person(ch.id(), null, bob), published.get(0).audience());
    assertEquals(StreamLog.Audience.channel(ch.id()), published.get(1).audience());

    published.clear();
    var secret =
        threads
            .createThread(
                ada, ch.id(), "s1", "Secret", "hi", ThreadStore.Visibility.RESTRICTED, List.of())
            .value();
    assertEquals(
        List.of(StreamLog.EventType.THREAD_ADDED, StreamLog.EventType.MESSAGE_ADDED),
        published.stream().map(item -> item.event().type()).toList());
    assertEquals(
        StreamLog.Audience.thread(ch.id(), secret.id(), List.of(ada)), published.get(0).audience());
    assertEquals(
        StreamLog.Audience.thread(ch.id(), secret.id(), List.of(ada)), published.get(1).audience());

    published.clear();
    threads.addParticipant(ada, secret.id(), bob);
    var both = Stream.of(ada, bob).sorted().toList();
    assertEquals(
        List.of(
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.THREAD_ADDED,
            StreamLog.EventType.COUNTS_CHANGED),
        published.stream().map(item -> item.event().type()).toList());
    assertEquals(
        StreamLog.Audience.thread(ch.id(), secret.id(), both), published.get(0).audience());
    assertEquals(StreamLog.Audience.person(ch.id(), secret.id(), bob), published.get(1).audience());
    assertEquals(StreamLog.Audience.personOnly(bob), published.get(2).audience());

    published.clear();
    threadMessages.postMessage(
        bob, secret.id(), "m2", "secret reply", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.THREAD_READ,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        published.stream().map(item -> item.event().type()).toList(),
        "bob had not read the thread he was added to: his other devices are told his post read it");
    assertEquals(
        StreamLog.Audience.thread(ch.id(), secret.id(), both), published.getFirst().audience());
    assertEquals(StreamLog.Audience.person(ch.id(), secret.id(), bob), published.get(1).audience());
    assertEquals(StreamLog.Audience.personOnly(bob), published.get(2).audience());
    assertEquals(StreamLog.Audience.personOnly(ada), published.get(3).audience());

    published.clear();
    threads.removeParticipant(ada, secret.id(), bob);
    assertEquals(
        List.of(StreamLog.EventType.THREAD_CHANGED, StreamLog.EventType.THREAD_REMOVED),
        published.stream().map(item -> item.event().type()).toList());
    assertEquals(
        StreamLog.Audience.thread(ch.id(), secret.id(), List.of(ada)), published.get(0).audience());
    assertEquals(StreamLog.Audience.person(ch.id(), secret.id(), bob), published.get(1).audience());

    published.clear();
    channels.removeMember(ada, ch.id(), bob);
    assertEquals(
        List.of(StreamLog.EventType.CHANNEL_REMOVED, StreamLog.EventType.MEMBER_CHANGED),
        published.stream().map(item -> item.event().type()).toList());
    assertEquals(StreamLog.Audience.person(ch.id(), null, bob), published.get(0).audience());
    assertEquals(StreamLog.Audience.channel(ch.id()), published.get(1).audience());

    published.clear();
    assertThrows(
        IllegalStateException.class,
        () ->
            db.transaction(
                () -> {
                  threadMessages.postMessage(
                      ada,
                      secret.id(),
                      "m-rollback",
                      "never committed",
                      ThreadMessages.ReplyWhen.NOW,
                      List.of());
                  throw new IllegalStateException("abort");
                }));
    assertEquals(List.of(), published, "rolled-back transaction publishes nothing");
  }

  @Test
  void everySharedEventOmitsPerPersonFieldsAndEveryChannelEventIsTargeted() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, ch.id(), "app");
    channels.addMember(ada, ch.id(), bob);
    var open =
        threads
            .createThread(
                ada, ch.id(), "t1", "Open", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var secret =
        threads
            .createThread(
                ada, ch.id(), "t2", "Secret", "shh", ThreadStore.Visibility.RESTRICTED, List.of())
            .value();
    threads.addParticipant(ada, secret.id(), bob);
    var posted =
        threadMessages.postMessage(
            ada, open.id(), "m2", "reply", ThreadMessages.ReplyWhen.NOW, List.of(bob));
    threadMessages.postMessage(
        ada, open.id(), "m3", "again", ThreadMessages.ReplyWhen.NOW, List.of(bob));
    var tasks = new TaskStore(db, log, DateTimeUtils::now);
    tasks.put(ada, open.id(), new TaskStore.Change(null, null, null, null, null, null));
    tasks.remove(ada, open.id());
    new ComputerStore(db, log, InstantSource.system())
        .begin(ada, open.id(), List.of("t-1"), 4, true);
    Acting.as("ada", () -> new ProjectStore(db).upsert(TestDefinitions.named("app")));
    new EnvironmentStore(db, log, InstantSource.system())
        .retell(ch.id(), EnvironmentStoreTest.nothingKnown());
    var runnerStore = new RunnerStore(db, log, InstantSource.system());
    var cloudRunner =
        runnerStore.enroll("node-1", RunnerStore.Kind.CLOUD_INCUS, null, 8, ada).value().runner();
    runnerStore.revoke(cloudRunner.id());
    var macRunner =
        runnerStore.enroll("ada-mac", RunnerStore.Kind.PERSONAL_MAC, ada, 4, ada).value().runner();
    runnerStore.revoke(macRunner.id());
    new DatabaseCatalog(db).updateName("Standard Applied", log, InstantSource.system());
    new TerminalSessionTitleStore(db, log, InstantSource.system())
        .notifySessionsChanged(ada, open.id());
    db.transaction(
        () ->
            log.append(
                StreamLog.Audience.thread(ch.id(), open.id(), null),
                StreamLog.EventType.MESSAGE_CHANGED,
                MessagingObjects.messageObject(posted.value()),
                DateTimeUtils.now()));
    channels.readThread(bob, open.id(), 3L);
    channels.readChannel(bob, ch.id(), ChannelStoreTest.position(db));
    threads.removeParticipant(ada, secret.id(), bob);
    channels.removeMember(ada, ch.id(), bob);
    db.transaction(
        () -> {
          log.append(
              StreamLog.Audience.company(),
              StreamLog.EventType.PERSON_CHANGED,
              MessagingObjects.personChangedObject(ada, "Ada", "ada", "member", true),
              DateTimeUtils.now());
          log.append(
              StreamLog.Audience.personOnly(ada),
              StreamLog.EventType.AGENT_AUTH_CHANGED,
              AgentAuthStore.eventPayload(
                  "claude-code",
                  AgentAuthStore.Status.signedIn(AgentAuthStore.AuthSource.SUBSCRIPTION)),
              DateTimeUtils.now());
          log.append(
              StreamLog.Audience.company(),
              StreamLog.EventType.FOUNDATIONS_CHANGED,
              Map.of("kind", "skill", "id", "00000000-0000-7000-8000-000000000001"),
              DateTimeUtils.now());
          log.append(
              StreamLog.Audience.company(),
              StreamLog.EventType.ARTIFACT_PUBLISHED,
              Map.of("id", "00000000-0000-7000-8000-000000000002", "kind", "doc"),
              DateTimeUtils.now());
          log.append(
              StreamLog.Audience.company(),
              StreamLog.EventType.ARTIFACT_DELETED,
              Map.of("id", "00000000-0000-7000-8000-000000000002", "scope", "company"),
              DateTimeUtils.now());
          log.append(
              StreamLog.Audience.company(),
              StreamLog.EventType.WIDGET_STATE_CHANGED,
              Map.of(
                  "artifact_id",
                  "00000000-0000-7000-8000-000000000003",
                  "version",
                  1L,
                  "state",
                  Map.of("ok", true),
                  "updated_by",
                  ada,
                  "updated_at",
                  "2026-12-26T00:00:00Z"),
              DateTimeUtils.now());
        });
    log.appendBadgeChanged(ada, 2L, 1L, 1L, DateTimeUtils.now());
    CheckpointStore.announceChanged(log, open.id(), ada, DateTimeUtils.now());
    db.transaction(
        () ->
            log.append(
                StreamLog.Audience.company(),
                StreamLog.EventType.KNOWLEDGE_CHANGED,
                Map.of(
                    "id", "knw_00000000-0000-7000-8000-000000000001",
                    "scope", "company",
                    "path", "handbook.md",
                    "revision", 1,
                    "deleted", false),
                DateTimeUtils.now()));

    var seenTypes = EnumSet.noneOf(StreamLog.EventType.class);
    var personalTypes =
        Set.of(
            StreamLog.EventType.CHANNEL_ADDED,
            StreamLog.EventType.CHANNEL_CHANGED,
            StreamLog.EventType.CHANNEL_REMOVED,
            StreamLog.EventType.INBOX_ADDED,
            StreamLog.EventType.INBOX_CHANGED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.TERMINAL_SESSIONS_CHANGED,
            StreamLog.EventType.AGENT_AUTH_CHANGED,
            StreamLog.EventType.BADGE_CHANGED,
            StreamLog.EventType.CHECKPOINTS_CHANGED);

    for (var item : published) {
      var event = item.event();
      seenTypes.add(event.type());
      var envelope = YamlUtil.parseMap(event.payload());
      assertEquals(WireSchema.FIELD, envelope.keySet().iterator().next());
      assertEquals(WireSchema.VERSION, envelope.get(WireSchema.FIELD));
      assertEquals(event.type().wire(), envelope.get("type"));
      assertEquals(event.channelId(), envelope.get("channel_id"));
      if (event.threadId() != null) {
        assertEquals(event.threadId(), envelope.get("thread_id"));
      }
      @SuppressWarnings("unchecked")
      var object = (Map<String, Object>) envelope.get("object");
      assertNotNull(object);
      if (personalTypes.contains(event.type())) {
        assertNotNull(event.personId(), "a personal event is person-targeted: " + event.type());
      }
      if (event.personId() == null) {
        assertFalse(
            object.containsKey("last_read_seq"),
            "shared event must not carry last_read_seq: " + event.type());
        assertFalse(
            object.containsKey("unread"), "shared event must not carry unread: " + event.type());
      }
    }
    assertEquals(EnumSet.allOf(StreamLog.EventType.class), seenTypes);

    assertEquals(
        "Shared stream event must not carry per-person read state.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    db.transaction(
                        () ->
                            log.append(
                                StreamLog.Audience.channel(ch.id()),
                                StreamLog.EventType.CHANNEL_CHANGED,
                                MessagingObjects.channelObject(ch),
                                DateTimeUtils.now())))
            .getMessage());
    assertEquals(
        "Shared stream event must not carry per-person read state.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    db.transaction(
                        () ->
                            log.append(
                                StreamLog.Audience.thread(ch.id(), open.id(), null),
                                StreamLog.EventType.THREAD_CHANGED,
                                MessagingObjects.threadObject(open, true),
                                DateTimeUtils.now())))
            .getMessage());
    assertNull(
        StreamLog.Audience.thread(ch.id(), open.id(), null).participants(),
        "channel-visible thread audience has null participants");
  }

  @Test
  void openAndPageHoldFixedCountsAndIndexedPlansOnSmallAndLargeLogs() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, ch.id(), "app");
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t1", "Work", "one", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    for (var i = 0; i < 8; i++) {
      threadMessages.postMessage(
          ada, thread.id(), "m-small-" + i, "msg " + i, ThreadMessages.ReplyWhen.NOW, List.of());
    }

    var smallPos = log.position();
    var beforeSmallOpen = db.statements();
    var smallOpening = log.open(ada, opening -> opening);
    assertEquals(OPEN_STATEMENTS, db.statements() - beforeSmallOpen);
    assertEquals(smallPos, smallOpening.position());

    var beforeSmallPage = db.statements();
    var smallPage = log.page(ada, 0L, smallPos);
    assertEquals(PAGE_STATEMENTS, db.statements() - beforeSmallPage);
    assertEquals(smallPos, smallPage.size());

    var at = DateTimeUtils.now();
    db.transaction(
        () -> {
          for (var i = 0; i < 5_000; i++) {
            db.execute(
                StreamLog.INSERT_SQL,
                ch.id(),
                thread.id(),
                null,
                StreamLog.EventType.MESSAGE_ADDED.wire(),
                "{\"type\":\"message.added\"}",
                at);
          }
        });

    var largePos = log.position();
    var beforeLargeOpen = db.statements();
    var largeOpening = log.open(ada, opening -> opening);
    assertEquals(OPEN_STATEMENTS, db.statements() - beforeLargeOpen);
    assertEquals(largePos, largeOpening.position());

    var beforeLargePage = db.statements();
    var largePage = log.page(ada, largePos - MessagingLimits.STREAM_PAGE, largePos);
    assertEquals(PAGE_STATEMENTS, db.statements() - beforeLargePage);
    assertEquals(MessagingLimits.STREAM_PAGE, largePage.size());

    var pagePlan = explain(StreamLog.PAGE_SQL, largePos - 10L, largePos, ada);
    assertFalse(pagePlan.contains("SCAN"), pagePlan);
    assertFalse(pagePlan.contains("USE TEMP B-TREE"), pagePlan);
    assertTrue(pagePlan.contains("SEARCH e USING INTEGER PRIMARY KEY"), pagePlan);
    assertTrue(pagePlan.contains("SEARCH m USING PRIMARY KEY"), pagePlan);
    assertTrue(pagePlan.contains("SEARCH t USING INDEX"), pagePlan);
    assertTrue(pagePlan.contains("SEARCH p USING PRIMARY KEY"), pagePlan);

    var channelsPlan = explain(StreamLog.ACTIVE_CHANNELS_SQL, ada);
    assertFalse(channelsPlan.contains("SCAN"), channelsPlan);
    assertFalse(channelsPlan.contains("USE TEMP B-TREE"), channelsPlan);

    var floorPlan = explain(StreamLog.FLOOR_SQL);
    assertTrue(floorPlan.contains("SEARCH stream_events"), floorPlan);
    assertFalse(floorPlan.contains("SCAN stream_events"), floorPlan);

    var trimPlan = explain(StreamLog.TRIM_SQL, at);
    assertFalse(trimPlan.contains("USE TEMP B-TREE"), trimPlan);
    assertTrue(trimPlan.contains("SEARCH stream_events USING INTEGER PRIMARY KEY"), trimPlan);
  }

  /** What the stream's listener heard, in the order it heard it. */
  private List<String> listen() {
    var heard = new ArrayList<String>();
    db.streamListener(
        new StreamLog.Listener() {
          @Override
          public void appended(StreamLog.Event event, StreamLog.Audience audience) {
            var member = (Map<?, ?>) YamlUtil.parseMap(event.payload()).get("object");
            heard.add(locked() + event.type().wire() + " " + audience.channelId() + " " + member);
          }

          @Override
          public void personEnded(String personId) {
            heard.add(locked() + "person " + personId);
          }

          @Override
          public void credentialEnded(String credentialHash) {
            heard.add(locked() + "credential " + credentialHash);
          }
        });
    return heard;
  }

  /** Empty when the listener is told under the connection's lock, as it must be. */
  private String locked() {
    return db.inScope() ? "" : "told outside the connection's lock: ";
  }

  private static String left(String channelId, String id, String name, String handle) {
    return "member.changed "
        + channelId
        + " {channel_id="
        + channelId
        + ", kind=person, id="
        + id
        + ", name="
        + name
        + ", handle="
        + handle
        + ", left=true}";
  }

  private static String personChanged(
      String id, String name, String handle, String role, boolean active) {
    return "person.changed  {person={id="
        + id
        + ", name="
        + name
        + ", handle="
        + handle
        + ", role="
        + role
        + ", active="
        + active
        + "}}";
  }

  @Test
  void aRemovalTellsTheStreamThePersonEndedAndThenThatTheyLeftEachChannelTheyWereActiveIn() {
    var nameless = fdes.add("dee", "", null, "member").id();
    var alpha = channels.createChannel(ada, "c1", "alpha").value().id();
    var beta = channels.createChannel(ada, "c2", "beta").value().id();
    var gone = channels.createChannel(ada, "c3", "gone").value().id();
    for (var channel : List.of(alpha, beta, gone)) {
      channels.addMember(ada, channel, bob);
    }
    channels.addMember(ada, alpha, nameless);
    channels.removeMember(ada, gone, bob);
    var heard = listen();
    var position = log.position();

    assertThrows(
        IllegalStateException.class,
        () ->
            db.transaction(
                () -> {
                  fdes.remove(bob);
                  throw new IllegalStateException("rollback");
                }));
    assertEquals(List.of(), heard, "a removal that rolled back tells no one");
    assertEquals(position, log.position());

    fdes.remove(bob);

    var first = Stream.of(alpha, beta).sorted().toList();
    assertEquals(
        List.of(
            "person " + bob,
            left(first.get(0), bob, "Bob", "bob"),
            left(first.get(1), bob, "Bob", "bob"),
            personChanged(bob, "Bob", "bob", "member", false)),
        heard,
        "the person ends first, so their streams are closed before the events are offered");
    assertEquals(position + 3, log.position());
    var listed =
        channels.members(ada, alpha).value().stream()
            .filter(member -> member.id().equals(bob))
            .findFirst()
            .orElseThrow();
    assertEquals(
        ChannelMembership.basicMember(
            alpha, ChannelStore.MemberKind.PERSON, bob, "Bob", null, true, null),
        listed);

    heard.clear();
    fdes.remove(nameless);
    assertEquals(
        List.of(
            "person " + nameless,
            left(alpha, nameless, "dee", "dee"),
            personChanged(nameless, "dee", "dee", "member", false)),
        heard);

    heard.clear();
    fdes.remove(carol);
    assertEquals(
        List.of("person " + carol, personChanged(carol, "Carol", "carol", "member", false)),
        heard,
        "a member of no channel leaves none");
  }

  @Test
  void everyRosterPathThatRemovesOrDisablesAPersonTellsTheStream() {
    var heard = listen();
    fdes.replicate("kim", "main-kim", "Kim", null, "member", "active", null);
    fdes.replicate("lee", "main-lee", "Lee", null, "member", "active", null);
    var kim = fdes.byHandle("kim").orElseThrow().id();
    var lee = fdes.byHandle("lee").orElseThrow().id();
    assertEquals(
        List.of(
            personChanged(kim, "Kim", "kim", "member", true),
            personChanged(lee, "Lee", "lee", "member", true)),
        heard,
        "a person main lists as active ends no stream");
    heard.clear();
    var channel = channels.createChannel(ada, "c1", "app").value().id();
    EnvironmentStoreTest.link(db, channel, "app");
    channels.addMember(ada, channel, lee);
    heard.clear();

    assertEquals(List.of("kim"), fdes.withdraw(List.of("main-lee"), "ada"));
    assertEquals(
        List.of("person " + kim, personChanged(kim, "kim", "kim", "member", false)), heard);
    heard.clear();

    fdes.replicate("kim", "main-kim", "Kim", null, "member", "disabled", null);
    assertEquals(
        List.of("person " + kim, personChanged(kim, "Kim", "kim", "member", false)),
        heard,
        "a person main lists as disabled");
    heard.clear();

    assertEquals(List.of("lee"), fdes.removeUndescribed(List.of("main-kim"), "ada"));
    assertEquals(
        List.of(
            "person " + lee,
            left(channel, lee, "Lee", "lee"),
            personChanged(lee, "Lee", "lee", "member", false)),
        heard);
    heard.clear();

    var movedBob = fdes.moveAside("bob");
    assertEquals(
        List.of("person " + bob, personChanged(bob, "Bob", movedBob, "member", false)), heard);
    heard.clear();

    assertEquals(List.of("carol"), fdes.disableUnlisted(List.of(), "ada"));
    assertEquals(
        List.of("person " + carol, personChanged(carol, "Carol", "carol", "member", false)), heard);
    heard.clear();

    assertThrows(
        IllegalStateException.class,
        () ->
            db.transaction(
                () -> {
                  fdes.disableUnlisted(List.of(), "nobody");
                  throw new IllegalStateException("rollback");
                }));
    assertEquals(List.of(), heard, "a disable that rolled back tells no one");
    assertTrue(fdes.byId(ada).orElseThrow().active());
  }

  @Test
  void everyCredentialDeletedThroughItsStoreTellsTheStreamItsHash() {
    var tokens = new TokenStore(db);
    var sessions = new AuthSessionStore(db);
    var heard = listen();

    var token = tokens.create("tok-bob", "member", bob, null).token();
    tokens.create("tok-ada", "member", ada, null);
    assertThrows(
        IllegalStateException.class,
        () ->
            db.transaction(
                () -> {
                  tokens.revoke("tok-bob");
                  throw new IllegalStateException("rollback");
                }));
    assertEquals(List.of(), heard, "a revoke that rolled back tells no one");
    assertTrue(tokens.revoke("tok-bob"));
    assertEquals(List.of("credential " + Secrets.hash(token)), heard);
    assertFalse(tokens.revoke("tok-bob"));
    assertEquals(1, heard.size(), "a token already gone ends nothing");
    heard.clear();

    var session = sessions.create(bob, Duration.ofHours(1)).token();
    assertTrue(sessions.revoke(session));
    assertFalse(sessions.revoke(session));
    assertEquals(List.of("credential " + Secrets.hash(session)), heard);
    heard.clear();

    var one = sessions.create(bob, Duration.ofHours(1)).token();
    var two = sessions.create(bob, Duration.ofHours(1)).token();
    sessions.create(ada, Duration.ofHours(1));
    assertEquals(2, sessions.revokeForFde(bob));
    assertEquals(
        Set.of("credential " + Secrets.hash(one), "credential " + Secrets.hash(two)),
        Set.copyOf(heard));
    heard.clear();

    var passkey = new byte[] {1, 2, 3};
    new WebauthnCredentialStore(db)
        .save(
            new RegisteredCredential(passkey, new byte[] {9}, -7, 0, null, false, false), bob, "k");
    var signedIn = sessions.createSignedInWith(bob, passkey, Duration.ofHours(1)).orElseThrow();
    assertEquals(1, sessions.revokeMintedBy(passkey));
    assertEquals(List.of("credential " + Secrets.hash(signedIn.token())), heard);
    heard.clear();

    var shortToken = tokens.create("tok-short", "member", bob, Duration.ofMinutes(1)).token();
    var shortSession = sessions.create(bob, Duration.ofMinutes(1)).token();
    DateTimeUtils.clock = Clock.offset(DateTimeUtils.clock, Duration.ofMinutes(2));
    assertTrue(tokens.validate(shortToken).isEmpty());
    assertTrue(sessions.validate(shortSession).isEmpty());
    assertEquals(
        List.of(
            "credential " + Secrets.hash(shortToken), "credential " + Secrets.hash(shortSession)),
        heard,
        "a credential found expired is deleted, and its streams end with it");
  }

  @Test
  void whoReadsResolvesChannelAndRestrictedAudiencesUnderSnapshotLock() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, ch.id(), "app");
    channels.addMember(ada, ch.id(), bob);
    var open =
        threads
            .createThread(
                ada, ch.id(), "t-open", "Open", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var secret =
        threads
            .createThread(
                ada,
                ch.id(),
                "t-secret",
                "Secret",
                "shh",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    threads.addParticipant(ada, secret.id(), bob);

    var openAudience = new ArrayList<StreamLog.Audience>();
    var inScope = new AtomicBoolean();
    log.whoReads(
        open.id(),
        audience -> {
          inScope.set(db.inScope());
          openAudience.add(audience);
        });
    assertTrue(inScope.get(), "whoReads invokes tell under the read snapshot lock");
    assertFalse(db.inScope());
    assertEquals(List.of(StreamLog.Audience.thread(ch.id(), open.id(), null)), openAudience);

    var secretAudience = new ArrayList<StreamLog.Audience>();
    log.whoReads(secret.id(), secretAudience::add);
    assertEquals(
        List.of(
            StreamLog.Audience.thread(ch.id(), secret.id(), Stream.of(ada, bob).sorted().toList())),
        secretAudience);

    threads.removeParticipant(ada, secret.id(), bob);
    fdes.remove(ada);
    var emptied = new ArrayList<StreamLog.Audience>();
    log.whoReads(secret.id(), emptied::add);
    assertEquals(
        List.of(StreamLog.Audience.thread(ch.id(), secret.id(), List.of())),
        emptied,
        "a restricted thread with no participants left never widens to the whole channel");

    var missing = new ArrayList<StreamLog.Audience>();
    log.whoReads(Ids.newId().toString(), missing::add);
    assertEquals(List.of(), missing);
  }

  @Test
  void appendMovingGivesTheObjectItsOwnPositionBeforeAndAfterTrimToEmpty() {
    var ch = channels.createChannel(ada, "c1", "app").value();
    EnvironmentStoreTest.link(db, ch.id(), "app");
    var at = DateTimeUtils.now();
    var given = new AtomicLong();

    var firstSeq =
        db.transaction(
            () ->
                log.appendMoving(
                    StreamLog.Audience.channel(ch.id()),
                    StreamLog.EventType.THREAD_ADDED,
                    seq -> {
                      given.set(seq);
                      return Map.of("activity", seq);
                    },
                    at));
    assertEquals(firstSeq, given.get());
    assertEquals(
        firstSeq,
        ((Number)
                ((Map<?, ?>) YamlUtil.parseMap(published.getLast().event().payload()).get("object"))
                    .get("activity"))
            .longValue());

    assertEquals(firstSeq, log.trim(at.plusSeconds(1)));
    assertEquals(firstSeq, log.position());
    assertEquals(firstSeq, log.floor());

    var afterTrimGiven = new AtomicLong();
    var afterTrimSeq =
        db.transaction(
            () ->
                log.appendMoving(
                    StreamLog.Audience.channel(ch.id()),
                    StreamLog.EventType.THREAD_CHANGED,
                    seq -> {
                      afterTrimGiven.set(seq);
                      return Map.of("activity", seq);
                    },
                    at.plusSeconds(2)));
    assertEquals(firstSeq + 1L, afterTrimSeq);
    assertEquals(afterTrimSeq, afterTrimGiven.get());
    assertEquals(
        afterTrimSeq,
        ((Number)
                ((Map<?, ?>) YamlUtil.parseMap(published.getLast().event().payload()).get("object"))
                    .get("activity"))
            .longValue());

    db.execute("UPDATE sqlite_sequence SET seq = 0 WHERE name = 'stream_events'");
    var mismatch =
        assertThrows(
            IllegalStateException.class,
            () ->
                db.transaction(
                    () ->
                        log.appendMoving(
                            StreamLog.Audience.channel(ch.id()),
                            StreamLog.EventType.THREAD_CHANGED,
                            seq -> Map.of("activity", seq),
                            at.plusSeconds(3))));
    assertEquals(
        "The stream's next position was " + (afterTrimSeq + 1L) + ", not 1.",
        mismatch.getMessage());
  }

  private String explain(String sql, Object... params) {
    var plan =
        String.join(
            "\n",
            db.query(
                "EXPLAIN QUERY PLAN " + sql, row -> Objects.toString(row.text(3), ""), params));
    assertFalse(plan.isEmpty(), sql);
    return plan;
  }
}
