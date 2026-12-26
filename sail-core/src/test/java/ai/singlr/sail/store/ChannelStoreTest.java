/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class ChannelStoreTest {

  private Sqlite db;
  private FdeStore fdes;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private String ada;
  private String bob;
  private String admin;
  private Clock savedClock;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-12-08T10:00:00.000Z"), ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
    ada = fdes.add("ada", "Ada Lovelace", "ada@example.com", "member").id();
    bob = fdes.add("bob", null, "bob@example.com", "member").id();
    admin = fdes.add("boss", "Boss Admin", "boss@example.com", "admin").id();
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void meReturnsPersonServerIdJoinedChannelsAndStreamPosition() {
    var start = ChannelStoreTest.position(db);
    var empty = channels.me(ada);
    assertEquals(start, empty.seq());
    assertEquals(
        new ChannelStore.Person(ada, "Ada Lovelace", "ada", "member"), empty.value().person());
    assertEquals(new DatabaseCatalog(db).id(), empty.value().serverId());
    assertEquals(List.of(), empty.value().channels());
    assertEquals(0, empty.value().inboxOpen());
    assertEquals(0, empty.value().tasksOpen());
    assertEquals(0, empty.value().running());

    var bobMe = channels.me(bob);
    assertEquals(new ChannelStore.Person(bob, "bob", "bob", "member"), bobMe.value().person());

    var adminMe = channels.me(admin);
    assertEquals(
        new ChannelStore.Person(admin, "Boss Admin", "boss", "admin"), adminMe.value().person());

    var ops = channels.createChannel(ada, "cl-ops", "ops").value();
    var app = channels.createChannel(ada, "cl-app", "app").value();
    var after = channels.me(ada);
    assertEquals(start + 2L, after.seq());
    assertEquals(List.of(app, ops), after.value().channels());
  }

  @Test
  void meRefusesUnknownOrDisabledPersonAsAbsent() {
    assertEquals(
        "Person not found.",
        assertThrows(MessagingNotFoundException.class, () -> channels.me("fde_missing"))
            .getMessage());

    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", bob);
    assertEquals(
        "Person not found.",
        assertThrows(MessagingNotFoundException.class, () -> channels.me(bob)).getMessage());
  }

  @Test
  void createChannelIsIdempotentOnCreatorAndClientIdAndRefusesConflicts() {
    var before = eventCount();
    var createdResult = channels.createChannel(ada, "cid-1", "app");
    assertTrue(createdResult.created());
    var created = createdResult.value();
    assertEquals("app", created.name());
    assertFalse(created.agentsPaused());
    assertFalse(created.unread());

    var replayed = channels.createChannel(ada, "cid-1", "app");
    assertFalse(replayed.created());
    assertEquals(created, replayed.value());
    assertEquals(before + 1L, eventCount(), "idempotent replay writes no event");

    assertEquals(
        "Client id 'cid-1' was already used for another channel.",
        assertThrows(
                MessagingConflictException.class, () -> channels.createChannel(ada, "cid-1", "ops"))
            .getMessage());
    assertEquals(
        "Channel name 'app' is already taken.",
        assertThrows(
                MessagingConflictException.class, () -> channels.createChannel(bob, "cid-2", "app"))
            .getMessage());

    var bobChannel = channels.createChannel(bob, "cid-1", "ops");
    assertTrue(bobChannel.created());
    assertEquals("ops", bobChannel.value().name());

    var allEvents = readEvents();
    var events = allEvents.subList((int) before, allEvents.size());
    assertEquals(2, events.size());
    assertEquals("channel.added", events.getFirst().get("type"));
    assertEquals(ada, events.getFirst().get("person_id"));
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "type",
            "channel.added",
            "channel_id",
            created.id(),
            "object",
            Map.of(
                "id",
                created.id(),
                "name",
                "app",
                "agents_paused",
                false,
                "unread",
                false,
                "needs_you",
                false,
                "notifications",
                "all",
                "pinned",
                false)),
        YamlUtil.parseMap((String) events.getFirst().get("payload")));
  }

  @Test
  void aRetriedCreateAnswersTheChannelAsItsCreatorSeesItNowAndNotOnceTheyLeft() {
    var channel = channels.createChannel(ada, "cid-1", "app").value();
    channels.addMember(ada, channel.id(), bob);
    threads.createThread(
        bob, channel.id(), "t1", "", "news", ThreadStore.Visibility.CHANNEL, List.of());

    var again = channels.createChannel(ada, "cid-1", "app");
    assertFalse(again.created());
    assertTrue(again.value().unread());

    channels.removeMember(ada, channel.id(), ada);
    assertEquals(
        "Channel not found.",
        assertThrows(
                MessagingNotFoundException.class, () -> channels.createChannel(ada, "cid-1", "app"))
            .getMessage());
  }

  @Test
  void createChannelRequiresActiveCaller() {
    assertEquals(
        "Caller is not an active person.",
        assertThrows(
                IllegalArgumentException.class,
                () -> channels.createChannel("fde_ghost", "c1", "app"))
            .getMessage());

    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", bob);
    assertEquals(
        "Caller is not an active person.",
        assertThrows(IllegalArgumentException.class, () -> channels.createChannel(bob, "c1", "app"))
            .getMessage());
  }

  @Test
  void addAndRemoveMembersEmitEventsPreserveHistoryAndClearRestrictedParticipation() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    var beforeAdd = eventCount();

    var addedResult = channels.addMember(ada, channel.id(), bob);
    assertTrue(addedResult.created());
    var added = addedResult.value();
    assertEquals(
        ChannelMembership.basicMember(
            channel.id(), ChannelStore.MemberKind.PERSON, bob, "bob", "bob", false, null),
        added);
    assertEquals(beforeAdd + 2, eventCount());

    var replayAdd = channels.addMember(ada, channel.id(), bob);
    assertFalse(replayAdd.created());
    assertEquals(added, replayAdd.value());
    assertEquals(beforeAdd + 2, eventCount(), "adding a current member writes nothing");

    var restricted =
        threads
            .createThread(
                ada,
                channel.id(),
                "t1",
                "Secret",
                "hello",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    threads.addParticipant(ada, restricted.id(), bob);
    assertEquals(1, threads.threads(bob, channel.id(), null, null).value().threads().size());

    var eventsBeforeRemove = eventCount();
    channels.removeMember(ada, channel.id(), bob);
    assertEquals(eventsBeforeRemove + 3, eventCount());

    var membersAfterRemove = channels.members(ada, channel.id()).value();
    var expectedMembers =
        Stream.of(
                ChannelMembership.basicMember(
                    channel.id(),
                    ChannelStore.MemberKind.PERSON,
                    ada,
                    "Ada Lovelace",
                    "ada",
                    false,
                    null),
                ChannelMembership.basicMember(
                    channel.id(), ChannelStore.MemberKind.PERSON, bob, "bob", "bob", true, null))
            .sorted(Comparator.comparing(ChannelStore.Member::id))
            .toList();
    assertEquals(expectedMembers, membersAfterRemove);

    channels.removeMember(ada, channel.id(), bob);
    channels.removeMember(ada, channel.id(), admin);
    assertEquals(
        eventsBeforeRemove + 3,
        eventCount(),
        "removing someone already left or never a member writes nothing");

    assertEquals(
        "Channel not found.",
        assertThrows(MessagingNotFoundException.class, () -> channels.members(bob, channel.id()))
            .getMessage());

    threads.createThread(
        ada,
        channel.id(),
        "t-while-away",
        "News",
        "posted while bob left",
        ThreadStore.Visibility.CHANNEL,
        List.of());

    var eventsBeforeReAdd = eventCount();
    var reAddedResult = channels.addMember(ada, channel.id(), bob);
    assertTrue(reAddedResult.created());
    var reAdded = reAddedResult.value();
    assertFalse(reAdded.left());
    assertFalse(
        channels.me(bob).value().channels().getFirst().unread(),
        "what was posted while bob was away is read for him, as for anyone who joins");
    assertEquals(eventsBeforeReAdd + 2, eventCount());
    assertEquals(
        1,
        threads.threads(bob, channel.id(), null, null).value().threads().size(),
        "re-adding a member does not restore restricted thread participation");

    var latest = readEvents();
    var channelAdded = latest.get(latest.size() - 2);
    var memberChanged = latest.getLast();
    assertEquals("channel.added", channelAdded.get("type"));
    assertEquals(bob, channelAdded.get("person_id"));
    assertEquals("member.changed", memberChanged.get("type"));
    assertEquals(null, memberChanged.get("person_id"));
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "type",
            "channel.added",
            "channel_id",
            channel.id(),
            "object",
            Map.of(
                "id",
                channel.id(),
                "name",
                "app",
                "agents_paused",
                false,
                "unread",
                false,
                "needs_you",
                false,
                "notifications",
                "all",
                "pinned",
                false)),
        YamlUtil.parseMap((String) channelAdded.get("payload")));

    channels.removeMember(bob, channel.id(), bob);
    assertEquals(
        "Channel not found.",
        assertThrows(MessagingNotFoundException.class, () -> channels.members(bob, channel.id()))
            .getMessage(),
        "a member can remove themselves");

    channels.addMember(ada, channel.id(), bob);
    channels.readChannel(bob, channel.id(), position(db));
    channels.removeMember(bob, channel.id(), bob);
    channels.addMember(ada, channel.id(), bob);
    var afterReAdd = readEvents();
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "type",
            "channel.added",
            "channel_id",
            channel.id(),
            "object",
            Map.of(
                "id",
                channel.id(),
                "name",
                "app",
                "agents_paused",
                false,
                "unread",
                false,
                "needs_you",
                false,
                "notifications",
                "all",
                "pinned",
                false)),
        YamlUtil.parseMap((String) afterReAdd.get(afterReAdd.size() - 2).get("payload")));
  }

  @Test
  void aMemberRemovesThemselfAndOnlyTheCreatorRemovesSomeoneElse() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    channels.addMember(ada, channel.id(), bob);
    channels.addMember(bob, channel.id(), admin);
    var events = eventCount();

    assertEquals(
        "Only the channel's creator removes someone else: a member removes themself.",
        assertThrows(
                MessagingRefusedException.class,
                () -> channels.removeMember(bob, channel.id(), admin))
            .getMessage());
    assertEquals(
        "Only the channel's creator removes someone else: a member removes themself.",
        assertThrows(
                MessagingRefusedException.class,
                () -> channels.removeMember(admin, channel.id(), ada))
            .getMessage(),
        "an admin of the org is no creator of the channel");
    assertEquals(events, eventCount());

    channels.removeMember(ada, channel.id(), admin);
    channels.removeMember(bob, channel.id(), bob);
    assertEquals(
        List.of(true, true),
        channels.members(ada, channel.id()).value().stream()
            .filter(member -> !member.id().equals(ada))
            .map(ChannelStore.Member::left)
            .toList());
  }

  @Test
  void joiningCountsWhatTheChannelAlreadyHoldsAsRead() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    var thread =
        threads
            .createThread(
                ada,
                channel.id(),
                "t1",
                "",
                "before bob",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    threadMessages.postMessage(
        ada, thread.id(), "m2", "still before", ThreadMessages.ReplyWhen.NOW, List.of());

    channels.addMember(ada, channel.id(), bob);

    assertFalse(channels.me(bob).value().channels().getFirst().unread());
    assertEquals(
        2L,
        threads.threads(bob, channel.id(), null, null).value().threads().getFirst().lastReadSeq());

    threadMessages.postMessage(
        ada, thread.id(), "m3", "after bob joined", ThreadMessages.ReplyWhen.NOW, List.of());
    assertTrue(channels.me(bob).value().channels().getFirst().unread());
    assertEquals(
        2L,
        threads.threads(bob, channel.id(), null, null).value().threads().getFirst().lastReadSeq(),
        "what was there when bob joined stays read");
  }

  @Test
  void lastMemberCannotBeRemovedAndMembersMaxHolds() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    assertEquals(
        "Cannot remove the last remaining member of a channel.",
        assertThrows(
                MessagingConflictException.class,
                () -> channels.removeMember(ada, channel.id(), ada))
            .getMessage());

    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", bob);
    assertEquals(
        "Person to add is not an active person.",
        assertThrows(
                IllegalArgumentException.class, () -> channels.addMember(ada, channel.id(), bob))
            .getMessage());
    db.execute("UPDATE fdes SET status = 'active' WHERE id = ?", bob);

    db.transaction(
        () -> {
          for (var i = 1; i < MessagingLimits.MEMBERS_MAX; i++) {
            var id = "fde_fill_" + i;
            db.execute(
                "INSERT INTO channel_members"
                    + " (channel_id, member_id, kind, name, read_through, joined_at, left_at)"
                    + " VALUES (?1, ?2, 'person', ?2, 0, 1, NULL)",
                channel.id(),
                id);
          }
        });
    assertEquals(
        "Channel members must not exceed 1000 active members.",
        assertThrows(
                IllegalArgumentException.class, () -> channels.addMember(ada, channel.id(), bob))
            .getMessage());

    channels.removeMember(ada, channel.id(), "fde_fill_1");
    assertFalse(channels.addMember(ada, channel.id(), bob).value().left());
  }

  @Test
  void nonMemberAdminAndUnknownChannelProduceIdenticalNotFound() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    var unknown = Ids.newId().toString();

    var unknownErr =
        assertThrows(MessagingNotFoundException.class, () -> channels.members(ada, unknown));
    var nonMemberErr =
        assertThrows(MessagingNotFoundException.class, () -> channels.members(bob, channel.id()));
    var adminErr =
        assertThrows(MessagingNotFoundException.class, () -> channels.members(admin, channel.id()));

    assertEquals("Channel not found.", unknownErr.getMessage());
    assertEquals(unknownErr.getMessage(), nonMemberErr.getMessage());
    assertEquals(unknownErr.getMessage(), adminErr.getMessage());
    assertEquals(
        "Channel not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> channels.addMember(admin, channel.id(), bob))
            .getMessage());
    assertEquals(
        "Channel not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> channels.removeMember(admin, channel.id(), ada))
            .getMessage());
    assertEquals(
        "Channel not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> channels.readChannel(admin, channel.id(), position(db)))
            .getMessage());
  }

  @Test
  void readChannelMarksAllVisibleUnreadThreadsAndWritesNothingWhenAlreadyRead() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    channels.addMember(ada, channel.id(), bob);
    var t1 =
        threads
            .createThread(
                ada, channel.id(), "t1", "One", "first", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var t2 =
        threads
            .createThread(
                ada, channel.id(), "t2", "Two", "second", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    threadMessages.postMessage(
        ada, t2.id(), "m2", "reply", ThreadMessages.ReplyWhen.NOW, List.of());
    threads.createThread(
        ada, channel.id(), "t3", "Secret", "hidden", ThreadStore.Visibility.RESTRICTED, List.of());

    assertTrue(channels.me(bob).value().channels().getFirst().unread());
    var eventsBefore = eventCount();
    var marked = channels.readChannel(bob, channel.id(), position(db));
    assertFalse(marked.value().channel().unread());
    assertEquals(eventsBefore + 2, eventCount());
    assertFalse(channels.me(bob).value().channels().getFirst().unread());

    var listed = threads.threads(bob, channel.id(), null, null).value().threads();
    assertEquals(2, listed.size());
    assertEquals(t2.id(), listed.get(0).id());
    assertEquals(2L, listed.get(0).lastReadSeq());
    assertEquals(t1.id(), listed.get(1).id());
    assertEquals(1L, listed.get(1).lastReadSeq());

    var channelEvents = readEvents();
    var lastEvent = channelEvents.get(channelEvents.size() - 2);
    assertEquals("counts.changed", channelEvents.getLast().get("type"));
    assertEquals("channel.changed", lastEvent.get("type"));
    assertEquals(bob, lastEvent.get("person_id"));
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "type",
            "channel.changed",
            "channel_id",
            channel.id(),
            "object",
            Map.of(
                "id",
                channel.id(),
                "name",
                "app",
                "agents_paused",
                false,
                "unread",
                false,
                "needs_you",
                false,
                "notifications",
                "all",
                "pinned",
                false,
                "read_up_to",
                (int) marked.value().upTo())),
        YamlUtil.parseMap((String) lastEvent.get("payload")));

    var eventsAfter = eventCount();
    channels.readChannel(bob, channel.id(), position(db));
    assertEquals(eventsAfter, eventCount(), "reading an already-read channel writes nothing");
  }

  @Test
  void removingFdeFromRosterMarksMembershipLeftAndKeepsMessages() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    channels.addMember(ada, channel.id(), bob);
    var thread =
        threads
            .createThread(
                bob,
                channel.id(),
                "t1",
                "Bob's thread",
                "hello from bob",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();

    fdes.update("ada", "Countess Ada", "ada@example.com", "member");
    fdes.remove(bob);

    assertEquals(
        List.of("Countess Ada", "bob"),
        channels.members(ada, channel.id()).value().stream()
            .sorted(Comparator.comparing(ChannelStore.Member::name))
            .map(ChannelStore.Member::name)
            .toList(),
        "a person on the roster is named as it names them now, one removed as it last did");
    assertEquals(
        List.of(),
        threads.threads(ada, channel.id(), null, null).value().threads().getFirst().participants(),
        "one removed from the roster takes part in nothing");
    var member =
        channels.members(ada, channel.id()).value().stream()
            .filter(m -> m.id().equals(bob))
            .findFirst()
            .orElseThrow();
    assertTrue(member.left());
    assertEquals(
        "Channel not found.",
        assertThrows(MessagingNotFoundException.class, () -> channels.members(bob, channel.id()))
            .getMessage());
    assertEquals(
        1, threadMessages.messages(ada, thread.id(), null, null).value().messages().size());
  }

  @Test
  void membersAppendsOfferedAgentsInInstallOrderAndIgnoresMissingOrBrokenProjects() {
    var projects = new ProjectStore(db);
    Acting.as(
        "ada",
        () -> {
          projects.upsert(
              TestDefinitions.yaml(
                  """
                  name: app
                  agent:
                    type: codex
                    install: [codex, claude-code, antigravity]
                  """));
          projects.upsert(TestDefinitions.named("plain"));
        });
    var app = channels.createChannel(ada, "c-app", "app").value();
    var plain = channels.createChannel(ada, "c-plain", "plain").value();
    var broken = channels.createChannel(ada, "c-broken", "broken").value();
    EnvironmentStoreTest.link(db, app.id(), "app");
    EnvironmentStoreTest.link(db, plain.id(), "plain");
    EnvironmentStoreTest.link(db, broken.id(), "broken");
    db.execute(
        "INSERT INTO projects (name, definition, created_by, created_at, updated_by, updated_at)"
            + " VALUES ('broken', '{not valid json', 'ada', 1, 'ada', 1)");
    var eventsBefore = eventCount();

    var appMembers = channels.members(ada, app.id()).value();
    assertEquals(
        List.of(
            ChannelMembership.basicMember(
                app.id(), ChannelStore.MemberKind.PERSON, ada, "Ada Lovelace", "ada", false, null),
            ChannelMembership.basicMember(
                app.id(),
                ChannelStore.MemberKind.AGENT,
                "codex",
                "Codex CLI",
                "codex",
                false,
                "codex"),
            ChannelMembership.basicMember(
                app.id(),
                ChannelStore.MemberKind.AGENT,
                "claude-code",
                "Claude Code",
                "claude-code",
                false,
                "claude-code"),
            ChannelMembership.basicMember(
                app.id(),
                ChannelStore.MemberKind.AGENT,
                "antigravity",
                "Antigravity CLI",
                "antigravity",
                false,
                "antigravity")),
        appMembers);
    assertEquals(
        List.of(
            ChannelMembership.basicMember(
                plain.id(),
                ChannelStore.MemberKind.PERSON,
                ada,
                "Ada Lovelace",
                "ada",
                false,
                null)),
        channels.members(ada, plain.id()).value());
    assertEquals(
        List.of(
            ChannelMembership.basicMember(
                broken.id(),
                ChannelStore.MemberKind.PERSON,
                ada,
                "Ada Lovelace",
                "ada",
                false,
                null)),
        channels.members(ada, broken.id()).value());
    assertEquals(
        eventsBefore, eventCount(), "listing offered agents stores nothing and emits none");
  }

  private long eventCount() {
    return eventCount(db);
  }

  private List<Map<String, Object>> readEvents() {
    return readEvents(db);
  }

  /** Where the stream stands: what a channel read names when it reads everything there is. */
  static long position(Sqlite db) {
    return new StreamLog(db, StreamLog.Listener.NONE).position();
  }

  static long eventCount(Sqlite db) {
    return db.queryOne("SELECT COUNT(*) FROM stream_events", row -> row.integer(0)).orElseThrow();
  }

  static List<Map<String, Object>> readEvents(Sqlite db) {
    return db.query(
        "SELECT seq, channel_id, thread_id, person_id, type, payload FROM stream_events"
            + " ORDER BY seq ASC",
        row -> {
          var map = new LinkedHashMap<String, Object>();
          map.put("seq", row.integer(0));
          map.put("channel_id", row.text(1));
          map.put("thread_id", row.text(2));
          map.put("person_id", row.text(3));
          map.put("type", row.text(4));
          map.put("payload", row.text(5));
          return map;
        });
  }
}
