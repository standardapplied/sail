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
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.identity.Acting;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Store-level, query-plan, and migration tests for I19 (needs-you) and I20 (channel menu + thread
 * done).
 */
class NeedsYouAndChannelMenuStoreTest {

  private static final Instant AT = Instant.parse("2026-12-16T10:00:00Z");

  private Sqlite db;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages messages;
  private TaskStore tasks;
  private InboxStore inbox;
  private TurnStore turns;
  private AskStore asks;
  private ChatStore chats;
  private Clock savedClock;
  private String ada;
  private String bob;
  private String carol;
  private List<StreamLog.Event> events;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    events = new ArrayList<>();
    log = new StreamLog(db, (event, audience) -> events.add(event));
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    messages = new ThreadMessages(db, log);
    tasks = new TaskStore(db, log, () -> AT);
    inbox = new InboxStore(db, log, () -> AT);
    turns = new TurnStore(db, log);
    asks = turns.asks();
    chats = new ChatStore(db);
    var fdes = new FdeStore(db);
    ada = fdes.add("ada", "Ada", null, "admin").id();
    bob = fdes.add("bob", "Bob", null, "member").id();
    carol = fdes.add("carol", "Carol", null, "member").id();
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void inboxNeedsYouCountsOpenNonReviewItemsAcrossReadsWritesAndStreamEvents() {
    var ch = channels.createChannel(ada, "c-ny", "ops").value();
    channels.addMember(ada, ch.id(), bob);
    var t1 =
        threads
            .createThread(
                ada, ch.id(), "t1", "Ship", "hello", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var t2 =
        threads
            .createThread(
                ada, ch.id(), "t2", "Review", "body", ThreadStore.Visibility.CHANNEL, List.of())
            .value();

    // 1) Mention of bob -> open=1, needs_you=1
    events.clear();
    messages.postMessage(
        ada, t1.id(), "m1", "Bob check this", ThreadMessages.ReplyWhen.NOW, List.of(bob));
    assertEquals(1L, channels.me(bob).value().inboxOpen());
    assertEquals(1L, channels.me(bob).value().inboxNeedsYou());
    var mentionAdded = lastEvent(StreamLog.EventType.INBOX_ADDED, bob);
    assertEquals(1, objectOf(mentionAdded).get("inbox_open"));
    assertEquals(1, objectOf(mentionAdded).get("inbox_needs_you"));

    // 2) Task in review for bob -> open=2, needs_you STILL 1 (review is For review, not Needs you!)
    tasks.put(ada, t2.id(), new TaskStore.Change(null, bob, null, null, null, null));
    tasks.claim(ada, t2.id(), "cl-1", false, TaskStore.Claimer.PERSON);
    events.clear();
    tasks.put(
        ada, t2.id(), new TaskStore.Change(Task.Stage.IN_REVIEW, null, null, null, null, null));
    var bobMe = channels.me(bob).value();
    assertEquals(2L, bobMe.inboxOpen());
    assertEquals(1L, bobMe.inboxNeedsYou());
    var reviewAdded = lastEvent(StreamLog.EventType.INBOX_ADDED, bob);
    assertEquals(2, objectOf(reviewAdded).get("inbox_open"));
    assertEquals(1, objectOf(reviewAdded).get("inbox_needs_you"));

    var page = inbox.page(bob, null, null).value();
    assertEquals(2L, page.open());
    assertEquals(1L, page.needsYou());
    var mentionItem =
        page.items().stream()
            .filter(i -> i.kind() == InboxItem.Kind.MENTION)
            .findFirst()
            .orElseThrow();
    var reviewItem =
        page.items().stream()
            .filter(i -> i.kind() == InboxItem.Kind.REVIEW)
            .findFirst()
            .orElseThrow();

    // 3) Snoozing the review drops open 2 -> 1 while needs_you stays 1
    var snoozedReview = inbox.snooze(bob, reviewItem.id(), new InboxItem.NextReply()).value();
    assertEquals(1L, snoozedReview.open());
    assertEquals(1L, snoozedReview.needsYou());

    // 4) Marking the mention done drops both open and needs_you to 0
    var doneMention = inbox.done(bob, mentionItem.id()).value();
    assertEquals(0L, doneMention.open());
    assertEquals(0L, doneMention.needsYou());

    // 5) Reopening the mention raises both open and needs_you back to 1
    var reopened = inbox.reopen(bob, mentionItem.id()).value();
    assertEquals(1L, reopened.open());
    assertEquals(1L, reopened.needsYou());
    assertEquals(1L, inbox.page(bob, InboxStore.Filter.DONE, null, null).value().needsYou());
  }

  @Test
  void channelNeedsYouMatchesAskOverTaskPrecedenceVisibilityAndEmitsFlipsOnly() {
    Acting.as(
        "ada",
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        """
                        name: eng
                        agent:
                          type: claude-code
                          install: [claude-code]
                        """)));
    var ch = channels.createChannel(ada, "c-ask", "eng").value();
    EnvironmentStoreTest.link(db, ch.id(), "eng");
    channels.addMember(ada, ch.id(), bob);
    channels.addMember(ada, ch.id(), carol);

    var t1 =
        threads
            .createThread(
                ada,
                ch.id(),
                "t1",
                "Deploy",
                "go",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code"))
            .value();
    var t2 =
        threads
            .createThread(
                ada, ch.id(), "t2", "Secret", "priv", ThreadStore.Visibility.RESTRICTED, List.of())
            .value();

    // Task needs bob -> bob's channel.needs_you flips false -> true
    events.clear();
    tasks.put(ada, t1.id(), new TaskStore.Change(null, null, bob, null, null, null));
    assertTrue(channelOf(bob, ch.id()).needsYou());
    assertFalse(channelOf(ada, ch.id()).needsYou());
    assertEquals(
        true, objectOf(lastEvent(StreamLog.EventType.CHANNEL_CHANGED, bob)).get("needs_you"));

    // Open an ask addressed to ada on the SAME thread t1:
    // Because ThreadState checks (ask.to ?? task.needs), t1 now waits on ada, NOT bob!
    // So ada flips false -> true AND bob flips true -> false!
    var session = "s-precedence";
    chats.open(
        new ChatStore.Chat(
            session,
            ada,
            "eng",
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
            t1.id()));
    turns.claim(t1.id(), "claude-code", session, 0L, 1L).orElseThrow();
    events.clear();
    var ask1 =
        asks.asked(
                session,
                "req-1",
                "Run deploy?",
                List.of("allow", "deny"),
                Map.of("type", "permission", "id", "req-1"),
                AT)
            .orElseThrow();
    assertTrue(channelOf(ada, ch.id()).needsYou());
    assertFalse(channelOf(bob, ch.id()).needsYou());
    assertEquals(
        true, objectOf(lastEvent(StreamLog.EventType.CHANNEL_CHANGED, ada)).get("needs_you"));
    assertEquals(
        false, objectOf(lastEvent(StreamLog.EventType.CHANNEL_CHANGED, bob)).get("needs_you"));

    // Opening a second ask for ada does NOT emit a duplicate channel.changed
    events.clear();
    var ask2 =
        asks.asked(
                session,
                "req-2",
                "Second?",
                List.of("allow", "deny"),
                Map.of("type", "permission", "id", "req-2"),
                AT)
            .orElseThrow();
    assertTrue(
        events.stream().noneMatch(e -> e.type() == StreamLog.EventType.CHANNEL_CHANGED),
        "already needing ada: no redundant channel.changed");

    // Answering ask1 still leaves ask2 open -> no channel.changed flip yet
    events.clear();
    asks.answered(
        ada,
        t1.id(),
        ask1.seq(),
        "c-ans-1",
        new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()),
        AT);
    assertTrue(
        events.stream().noneMatch(e -> e.type() == StreamLog.EventType.CHANNEL_CHANGED),
        "ask2 still open for ada: no flip");

    // Withdrawing ask2 unshadows task.needs=bob -> ada flips true -> false, bob flips false ->
    // true!
    events.clear();
    asks.withdrawn(session, "req-2", AskStore.withdrawnSentence("claude-code"), AT);
    assertFalse(channelOf(ada, ch.id()).needsYou());
    assertTrue(channelOf(bob, ch.id()).needsYou());
    assertEquals(
        false, objectOf(lastEvent(StreamLog.EventType.CHANNEL_CHANGED, ada)).get("needs_you"));
    assertEquals(
        true, objectOf(lastEvent(StreamLog.EventType.CHANNEL_CHANGED, bob)).get("needs_you"));

    // Restricted thread t2 with task.needs = carol: carol must be a participant to see it.
    threads.addParticipant(ada, t2.id(), carol);
    events.clear();
    tasks.put(ada, t2.id(), new TaskStore.Change(null, null, carol, null, null, null));
    assertTrue(channelOf(carol, ch.id()).needsYou());
    assertEquals(
        true, objectOf(lastEvent(StreamLog.EventType.CHANNEL_CHANGED, carol)).get("needs_you"));

    // Removing carol from the restricted thread flips carol's channel.needs_you true -> false
    events.clear();
    threads.removeParticipant(ada, t2.id(), carol);
    assertFalse(channelOf(carol, ch.id()).needsYou());
    assertEquals(
        false, objectOf(lastEvent(StreamLog.EventType.CHANNEL_CHANGED, carol)).get("needs_you"));

    // Re-adding carol flips carol's channel.needs_you false -> true
    events.clear();
    threads.addParticipant(ada, t2.id(), carol);
    assertTrue(channelOf(carol, ch.id()).needsYou());
    assertEquals(
        true, objectOf(lastEvent(StreamLog.EventType.CHANNEL_CHANGED, carol)).get("needs_you"));
  }

  @Test
  void channelRenameNotificationsPinMarkAllReadArchiveAndThreadDoneWorkEndToEnd() {
    var zeta = channels.createChannel(ada, "c-z", "zeta").value();
    var alpha = channels.createChannel(ada, "c-a", "alpha").value();
    channels.addMember(ada, zeta.id(), bob);
    channels.addMember(ada, alpha.id(), bob);

    // Rename channel (same validation as createChannel — rejects untrimmed spaces),
    // conflict on taken, no-op writes nothing
    assertThrows(
        IllegalArgumentException.class,
        () -> channels.updateChannel(ada, zeta.id(), "  omega  ", false, null, null));
    events.clear();
    var renamed = channels.updateChannel(ada, zeta.id(), "omega", false, null, null).value();
    assertEquals("omega", renamed.name());
    assertEquals(1, events.size());
    assertEquals(StreamLog.EventType.CHANNEL_CHANGED, events.getFirst().type());
    assertEquals(null, events.getFirst().personId(), "rename emits shared channel.changed");
    assertFalse(objectOf(events.getFirst()).containsKey("unread"));
    assertFalse(objectOf(events.getFirst()).containsKey("needs_you"));
    assertFalse(objectOf(events.getFirst()).containsKey("pinned"));
    assertFalse(objectOf(events.getFirst()).containsKey("notifications"));

    events.clear();
    channels.updateChannel(ada, zeta.id(), "omega", false, null, null);
    assertTrue(events.isEmpty(), "unchanged rename is a no-op");

    assertThrows(
        MessagingConflictException.class,
        () -> channels.updateChannel(ada, zeta.id(), "alpha", false, null, null));

    // Notifications per-person, no-op skips event
    events.clear();
    var notif =
        channels.setNotifications(bob, zeta.id(), ChannelStore.Notifications.NEEDS_YOU).value();
    assertEquals(ChannelStore.Notifications.NEEDS_YOU, notif.notifications());
    assertEquals(ChannelStore.Notifications.ALL, channelOf(ada, zeta.id()).notifications());
    assertEquals(1, events.size());
    assertEquals(bob, events.getFirst().personId());
    events.clear();
    channels.setNotifications(bob, zeta.id(), ChannelStore.Notifications.NEEDS_YOU);
    assertTrue(events.isEmpty(), "same notifications level is a no-op");

    // Pinning orders pinned channels first in me.channels (per-person)
    assertEquals(
        List.of("alpha", "omega"),
        channels.me(bob).value().channels().stream().map(ChannelStore.Channel::name).toList());
    events.clear();
    var pinned = channels.setPinned(bob, zeta.id(), true).value();
    assertTrue(pinned.pinned());
    assertEquals(1, events.size());
    assertEquals(bob, events.getFirst().personId());
    assertEquals(
        List.of("omega", "alpha"),
        channels.me(bob).value().channels().stream().map(ChannelStore.Channel::name).toList(),
        "pinned channel moves first for bob");
    assertEquals(
        List.of("alpha", "omega"),
        channels.me(ada).value().channels().stream().map(ChannelStore.Channel::name).toList(),
        "ada's order is unaffected");
    events.clear();
    channels.setPinned(bob, zeta.id(), true);
    assertTrue(events.isEmpty(), "pinning already-pinned channel is a no-op");

    // Leaving and rejoining resets notifications and pinned to defaults
    channels.removeMember(bob, zeta.id(), bob);
    channels.addMember(ada, zeta.id(), bob);
    var rejoined = channelOf(bob, zeta.id());
    assertEquals(ChannelStore.Notifications.ALL, rejoined.notifications());
    assertFalse(rejoined.pinned());

    // Mark all read with null upTo marks all threads read and flips inbox_item.unread to false
    var t1 =
        threads
            .createThread(
                ada,
                zeta.id(),
                "t-read",
                "Check me",
                "hi bob",
                ThreadStore.Visibility.CHANNEL,
                List.of(bob))
            .value();
    tasks.put(ada, t1.id(), new TaskStore.Change(null, null, bob, null, null, null));
    assertTrue(channelOf(bob, zeta.id()).unread());
    assertTrue(channelOf(bob, zeta.id()).needsYou());
    assertTrue(inbox.page(bob, null, null).value().items().stream().allMatch(InboxItem::unread));

    var readAll = channels.readChannel(bob, zeta.id(), (Long) null).value();
    assertFalse(readAll.channel().unread());
    assertTrue(readAll.channel().needsYou(), "marking read keeps needs_you true");
    var remainingItems = inbox.page(bob, null, null).value().items();
    assertEquals(1, remainingItems.size(), "mention removed, waits item remains");
    assertFalse(remainingItems.getFirst().unread(), "waits item unread flipped to false");

    // Person-level thread done & reopen (on unread thread + preserves seq + stays done on new post)
    var t2 =
        threads
            .createThread(
                ada,
                zeta.id(),
                "t-done",
                "Chat",
                "opening",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    assertFalse(threads.thread(bob, t2.id()).value().done());
    events.clear();
    var done = threads.doneThread(bob, t2.id()).value();
    assertTrue(done.done());
    assertEquals(0L, done.lastReadSeq(), "marking done does not alter last_read_seq");
    assertFalse(threads.thread(ada, t2.id()).value().done(), "done is person-level");
    assertEquals(1, events.size());
    assertEquals(StreamLog.EventType.THREAD_CHANGED, events.getFirst().type());
    assertEquals(bob, events.getFirst().personId());
    assertEquals(true, objectOf(events.getFirst()).get("done"));

    // Idempotent done writes nothing
    events.clear();
    assertTrue(threads.doneThread(bob, t2.id()).value().done());
    assertTrue(events.isEmpty());

    // New message leaves thread done until reopened
    messages.postMessage(
        ada, t2.id(), "m-after", "follow up", ThreadMessages.ReplyWhen.NOW, List.of());
    assertTrue(threads.thread(bob, t2.id()).value().done());

    // Reopen clears done and emits personal thread.changed without "done"
    events.clear();
    var reopened = threads.reopenThread(bob, t2.id()).value();
    assertFalse(reopened.done());
    assertEquals(1, events.size());
    assertEquals(bob, events.getFirst().personId());
    assertFalse(objectOf(events.getFirst()).containsKey("done"));
    events.clear();
    assertFalse(threads.reopenThread(bob, t2.id()).value().done());
    assertTrue(events.isEmpty(), "reopening non-done thread is a no-op");

    // Archive channel hides from me/reads/inbox/tasks, emits channel.removed + inbox.removed,
    // and allows reusing the archived channel's name!
    events.clear();
    channels.archiveChannel(ada, zeta.id());
    assertEquals(
        List.of("alpha"),
        channels.me(ada).value().channels().stream().map(ChannelStore.Channel::name).toList());
    assertEquals(
        List.of("alpha"),
        channels.me(bob).value().channels().stream().map(ChannelStore.Channel::name).toList());
    assertEquals(0L, channels.me(bob).value().inboxOpen());
    assertEquals(0L, channels.me(bob).value().inboxNeedsYou());
    assertThrows(MessagingNotFoundException.class, () -> channels.members(ada, zeta.id()));
    assertThrows(MessagingNotFoundException.class, () -> threads.thread(ada, t1.id()));
    assertThrows(MessagingNotFoundException.class, () -> channels.archiveChannel(ada, zeta.id()));
    assertTrue(
        events.stream()
            .anyMatch(
                e -> e.type() == StreamLog.EventType.CHANNEL_REMOVED && ada.equals(e.personId())));
    assertTrue(
        events.stream()
            .anyMatch(
                e -> e.type() == StreamLog.EventType.CHANNEL_REMOVED && bob.equals(e.personId())));
    assertTrue(
        events.stream()
            .anyMatch(
                e -> e.type() == StreamLog.EventType.INBOX_REMOVED && bob.equals(e.personId())));

    // Reusing archived name succeeds in both createChannel and rename!
    var reused = channels.createChannel(ada, "c-reuse", "omega").value();
    assertEquals("omega", reused.name());
  }

  @Test
  void hotQueriesUseIndexedPlansWithZeroScansAndZeroTempBTree() {
    var ch = channels.createChannel(ada, "c-plan", "ops").value();
    var t =
        threads
            .createThread(
                ada, ch.id(), "t-p", "Plan", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();

    var plans =
        Map.of(
            "me_channels", explain(ChannelStore.ME_CHANNELS_SQL, ada),
            "channel_needs_you", explain(ChannelNeedsYou.NEEDS_YOU_SQL, ch.id(), ada),
            "channel_for_person", explain(ChannelNeedsYou.CHANNEL_FOR_PERSON_SQL, ch.id(), ada),
            "inbox_counts", explain(InboxItems.COUNTS_SQL, ada),
            "inbox_needs_you", explain(InboxItems.NEEDS_YOU_COUNT_SQL, ada),
            "thread_detail", explain(MessagingAccess.THREAD_DETAIL_SQL, t.id(), ada),
            "threads_page", explain(ThreadStore.THREADS_FIRST_PAGE_SQL, ch.id(), ada, 50));

    plans.forEach(
        (name, plan) -> {
          var withoutCoroutine = plan.replace("SCAN CONSTANT ROW", "").replace("SCAN s", "");
          assertFalse(withoutCoroutine.contains("SCAN"), name + " scanned:\n" + plan);
          if (!name.equals("me_channels")) {
            assertFalse(plan.contains("TEMP B-TREE"), name + " used temp B-tree:\n" + plan);
          }
        });
    assertTrue(plans.get("channel_needs_you").contains("idx_threads_open_ask"));
    assertTrue(plans.get("channel_needs_you").contains("idx_thread_tasks_needs"));
  }

  @Test
  void v1029DatabaseUpgradesCleanlyToV1030BackfillingOpenAskToAndAllowingArchivedNameReuse() {
    try (var upgrading = Sqlite.openMemory()) {
      upgrading.execute(SchemaManager.SCHEMA_VERSION_TABLE);
      SchemaManager.BASELINE.forEach(upgrading::execute);
      for (var migration : SchemaManager.MIGRATIONS) {
        if (migration.version() <= 1029) {
          migration.statements().forEach(upgrading::execute);
        }
      }
      upgrading.execute("INSERT INTO schema_version (version, applied_at) VALUES (1029, 1)");
      upgrading.execute(
          "INSERT INTO fdes (id, handle, display_name, created_at) VALUES ('fde_1', 'ada', 'Ada', 1)");
      upgrading.execute(
          "INSERT INTO channels (id, name, created_by, client_id, created_at)"
              + " VALUES ('c1', 'app', 'fde_1', 'cl1', 1)");
      upgrading.execute(
          "INSERT INTO channel_members (channel_id, member_id, kind, name, joined_at)"
              + " VALUES ('c1', 'fde_1', 'person', 'Ada', 1)");
      upgrading.execute(
          "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
              + " last_seq, last_author_id, last_text, last_at, activity, created_at)"
              + " VALUES ('t1', 'c1', 'Deploy', 'channel', 'fde_1', 'tc1', 2, 'claude-code', 'hi', 1, 2, 1)");
      upgrading.execute(
          "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to, since)"
              + " VALUES ('t1', 1, 'claude-code', 's1', 0, 1, 1)");
      upgrading.execute(
          "INSERT INTO messages (thread_id, seq, author_id, kind, text, at, event, turn, detail)"
              + " VALUES ('t1', 2, 'claude-code', 'ask', NULL, 2, 2, 1, ?1)",
          AskDetail.askJson(
              "fde_1", "r1", "Run?", List.of("allow", "deny"), Map.of("type", "permission"), null));
      upgrading.execute(
          "INSERT INTO projects (name, definition, created_by, created_at, updated_by, updated_at)"
              + " VALUES ('proj1', '{}', 'ada', 1, 'ada', 1)");
      upgrading.execute(
          "INSERT INTO channel_environments (channel_id, project) VALUES ('c1', 'proj1')");
      upgrading.execute(
          "INSERT INTO template_edits (channel_id, editor, since, phase)"
              + " VALUES ('c1', 'fde_1', 1, 'open')");
      upgrading.execute(
          "INSERT INTO routines (id, slug, name, trigger_kind, channel_id, owner_id, agent,"
              + " prompt, created_by, created_at, updated_at)"
              + " VALUES ('rt1', 'daily', 'Daily', 'manual', 'c1', 'fde_1', 'claude-code',"
              + " 'Check build', 'fde_1', 1, 1)");
      upgrading.execute(
          "INSERT INTO skills (id, slug, name, content_md, content_sha256, created_by,"
              + " updated_by, created_at, updated_at)"
              + " VALUES ('sk1', 'lint', 'Lint', '# lint', 'sha', 'fde_1', 'fde_1', 1, 1)");
      upgrading.execute(
          "INSERT INTO channel_skills (channel_id, skill_id, attached_by, attached_at)"
              + " VALUES ('c1', 'sk1', 'fde_1', 1)");
      upgrading.execute(
          "INSERT INTO integrations (id, slug, name, kind, transport_json, created_by,"
              + " updated_by, created_at, updated_at)"
              + " VALUES ('ig1', 'gh', 'GitHub', 'mcp_http', '{}', 'fde_1', 'fde_1', 1, 1)");
      upgrading.execute(
          "INSERT INTO channel_integrations (channel_id, integration_id, attached_by, attached_at)"
              + " VALUES ('c1', 'ig1', 'fde_1', 1)");

      new SchemaManager(upgrading).migrate();

      assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(upgrading).currentVersion());
      assertEquals(
          1L,
          upgrading.queryOne("PRAGMA foreign_keys", row -> row.integer(0)).orElseThrow(),
          "PRAGMA foreign_keys is restored to ON after migration 1030");
      assertEquals(
          "fde_1",
          upgrading
              .queryOne("SELECT open_ask_to FROM threads WHERE id = 't1'", row -> row.text(0))
              .orElseThrow(),
          "migration 1030 backfills open_ask_to from open turns");
      assertEquals(
          List.of(),
          upgrading.query("PRAGMA foreign_key_check", row -> row.text(0)),
          "foreign keys intact after channels rebuild");
      for (var table :
          List.of("routines", "channel_environments", "channel_skills", "template_edits")) {
        assertEquals(
            1L,
            upgrading
                .queryOne("SELECT COUNT(*) FROM " + table, row -> row.integer(0))
                .orElseThrow(),
            table + " rows survive channels table rebuild");
      }
      assertEquals(
          List.of(),
          upgrading.query(
              "SELECT name FROM sqlite_master WHERE type = 'table'"
                  + " AND name IN ('integrations', 'channel_integrations')",
              row -> row.text(0)));

      // Archiving c1 allows inserting a new active channel with name 'app'
      upgrading.execute("UPDATE channels SET archived_at = 100 WHERE id = 'c1'");
      upgrading.execute(
          "INSERT INTO channels (id, name, created_by, client_id, created_at)"
              + " VALUES ('c2', 'app', 'fde_1', 'cl2', 200)");
      assertEquals(
          2L,
          upgrading
              .queryOne("SELECT COUNT(*) FROM channels WHERE name = 'app'", row -> row.integer(0))
              .orElseThrow());
    }
  }

  @Test
  void restrictedParticipantThreadAddedUsesTargetsOwnDoneAndNeverLeaksCallersDone() {
    var ch = channels.createChannel(ada, "c-done-leak", "secret").value();
    channels.addMember(ada, ch.id(), bob);
    var restricted =
        threads
            .createThread(
                ada,
                ch.id(),
                "t-priv",
                "Private",
                "hello",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();

    // Ada marks the restricted thread done, then adds Bob: Bob's thread.added must NOT inherit done
    threads.doneThread(ada, restricted.id());
    events.clear();
    threads.addParticipant(ada, restricted.id(), bob);
    var addedForBob = lastEvent(StreamLog.EventType.THREAD_ADDED, bob);
    assertFalse(
        objectOf(addedForBob).containsKey("done"),
        "adding Bob to a restricted thread Ada marked done must not leak Ada's done flag");

    // Bob marks it done, gets removed, and is re-added: Bob's own done: true is preserved
    threads.doneThread(bob, restricted.id());
    threads.removeParticipant(ada, restricted.id(), bob);
    events.clear();
    threads.addParticipant(ada, restricted.id(), bob);
    var readdedForBob = lastEvent(StreamLog.EventType.THREAD_ADDED, bob);
    assertEquals(
        Boolean.TRUE,
        objectOf(readdedForBob).get("done"),
        "re-adding Bob preserves Bob's own done flag");
  }

  @Test
  void disabledMemberDoesNotReceiveChannelChangedOnNeedsYouFlip() {
    var ch = channels.createChannel(ada, "c-disabled", "ops").value();
    channels.addMember(ada, ch.id(), bob);
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t-dis", "Task", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();

    // Set task needing Bob while Bob is active, then disable Bob and clear needs:
    // flipping needs_you while disabled must emit no personal channel.changed for Bob
    tasks.put(ada, thread.id(), new TaskStore.Change(null, null, bob, null, null, null));
    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?1", bob);
    events.clear();
    tasks.put(
        ada,
        thread.id(),
        new TaskStore.Change(null, null, MessagingLimits.TASK_NEEDS_NOBODY, null, null, null));
    assertTrue(
        events.stream()
            .noneMatch(
                e -> e.type() == StreamLog.EventType.CHANNEL_CHANGED && bob.equals(e.personId())),
        "disabled member must not receive personal channel.changed on needs_you flip");
  }

  @Test
  void admittingMemberEmitsActualAgentsPausedAndNeedsYouAndArchivedUnlinkedChannelIgnored() {
    var ch = channels.createChannel(ada, "c-admit", "paused-ops").value();
    assertTrue(DefaultCompanyTemplate.hasUnlinkedChannel(db));
    channels.updateChannel(ada, ch.id(), false, null, true);
    var thread =
        threads
            .createThread(
                ada,
                ch.id(),
                "t-adm",
                "Wait on Bob",
                "hi",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    // Create task needing Bob before Bob leaves and rejoins
    channels.addMember(ada, ch.id(), bob);
    tasks.put(ada, thread.id(), new TaskStore.Change(null, null, bob, null, null, null));
    channels.removeMember(bob, ch.id(), bob);

    events.clear();
    channels.addMember(ada, ch.id(), bob);
    var added = lastEvent(StreamLog.EventType.CHANNEL_ADDED, bob);
    assertEquals(Boolean.TRUE, objectOf(added).get("agents_paused"));
    assertEquals(Boolean.TRUE, objectOf(added).get("needs_you"));

    // Archiving the only unlinked channel makes DefaultCompanyTemplate.hasUnlinkedChannel false
    channels.archiveChannel(ada, ch.id());
    assertFalse(
        DefaultCompanyTemplate.hasUnlinkedChannel(db),
        "archived unlinked channel must not count as an active unlinked channel");
  }

  private ChannelStore.Channel channelOf(String personId, String channelId) {
    return channels.me(personId).value().channels().stream()
        .filter(c -> c.id().equals(channelId))
        .findFirst()
        .orElseThrow();
  }

  private StreamLog.Event lastEvent(StreamLog.EventType type, String personId) {
    return events.reversed().stream()
        .filter(e -> e.type() == type && Objects.equals(e.personId(), personId))
        .findFirst()
        .orElseThrow();
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> objectOf(StreamLog.Event event) {
    return (Map<String, Object>) YamlUtil.parseMap(event.payload()).get("object");
  }

  private String explain(String sql, Object... params) {
    return String.join(
        "\n",
        db.query("EXPLAIN QUERY PLAN " + sql, row -> Objects.toString(row.text(3), ""), params));
  }
}
