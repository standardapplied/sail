/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Tests deterministic thread auto-titling from first messages and proactive routine runs (AD2). */
class ThreadTitlesTest {

  private static final Instant NOW = Instant.parse("2026-12-27T18:00:00Z");

  @TempDir Path tempDir;

  private Clock savedClock;
  private Sqlite db;
  private StreamLog streamLog;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages messages;
  private TurnStore turns;
  private ChatStore chats;
  private RoutineStore routines;
  private InstantSource clock;
  private String ada;
  private String bob;
  private String channelId;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(NOW, ZoneOffset.UTC);
    clock = InstantSource.fixed(NOW);
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    streamLog = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, streamLog);
    threads = new ThreadStore(db, streamLog);
    messages = new ThreadMessages(db, streamLog);
    turns = new TurnStore(db, streamLog);
    chats = new ChatStore(db);
    routines = new RoutineStore(db, clock);
    var fdes = new FdeStore(db);
    ada = fdes.add("ada", "Ada", "ada@example.com", "admin").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    Actor.run(
        Actor.system(), () -> new ProjectStore(db).upsert(DefaultCompanyTemplate.definition()));
    DefaultCompanyTemplate.register(db, DefaultCompanyTemplate.PROJECT, "v1");
    channelId = channels.createChannel(ada, "ch-1", "stead").value().id();
    channels.addMember(ada, channelId, bob);
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void derivesCleanSingleLineTitlesFromFirstMessage() {
    assertEquals("", ThreadTitles.fromFirstMessage(null));
    assertEquals("", ThreadTitles.fromFirstMessage("   \n\t  "));
    assertEquals("", ThreadTitles.fromFirstMessage("<@claude-code>"));
    assertEquals("", ThreadTitles.fromFirstMessage("<@claude-code>."));
    assertEquals("", ThreadTitles.fromFirstMessage("<@claude-code>?"));
    assertEquals("", ThreadTitles.fromFirstMessage("- [x]"));
    assertEquals("", ThreadTitles.fromFirstMessage("<@019abc-def>,  \n---\n```"));

    assertEquals(
        "Make a hello world artifact and publish it",
        ThreadTitles.fromFirstMessage(
            "<@019abc-def> Make a hello world artifact and publish it\nMore details below."));
    assertEquals(
        "Review PR 822 before cutting release",
        ThreadTitles.fromFirstMessage("<@claude-code>, : Review PR 822 before cutting release"));
    assertEquals(
        "Fix the build", ThreadTitles.fromFirstMessage("- [ ] <@claude-code>, Fix the build"));
    assertEquals("Review PR 822", ThreadTitles.fromFirstMessage("# <@claude-code>: Review PR 822"));
    assertEquals("Check CI", ThreadTitles.fromFirstMessage("> <@claude-code> - Check CI"));
    assertEquals("Actual title", ThreadTitles.fromFirstMessage("<@claude-code> ---\nActual title"));
    assertEquals("Heading", ThreadTitles.fromFirstMessage("\u3000### Heading"));
    assertEquals(
        "Weekly ops briefing",
        ThreadTitles.fromFirstMessage("\n---\n```md\n## **Weekly `ops` [briefing](https://x)**"));
    assertEquals(
        "Follow up with about Q3 budget",
        ThreadTitles.fromFirstMessage("- [ ] Follow up with <@bob> about Q3 budget"));
    assertEquals(
        "Keep \\<@literal> token intact",
        ThreadTitles.fromFirstMessage("Keep \\<@literal> token intact"));
    assertEquals(
        "Fix the broken build",
        ThreadTitles.fromFirstMessage("<@claude-code>\nFix the broken build"));
  }

  @Test
  void preservesIdentifiersAndUnwrapsLinksLinearlyWithoutCorruption() {
    assertEquals(
        "Fix __init__.py startup and 2**10 overflow",
        ThreadTitles.fromFirstMessage("Fix __init__.py startup and 2**10 overflow"));
    assertEquals("__init__", ThreadTitles.fromFirstMessage("__init__"));
    assertEquals("foo and bar", ThreadTitles.fromFirstMessage("**foo** and **bar**"));
    assertEquals(
        "Morning briefing (Dec 30): Nothing has changed",
        ThreadTitles.fromFirstMessage("**Morning briefing (Dec 30):** Nothing has changed"));
    assertEquals(
        "Urgent update with italic and old new",
        ThreadTitles.fromFirstMessage("***Urgent*** update with _italic_ and ~~old~~ *new*"));
    assertEquals(
        "2*3 and 4*5 with snake_case_var",
        ThreadTitles.fromFirstMessage("2*3 and 4*5 with snake_case_var"));
    assertEquals(
        "Check x*y*z and x**2 + y**2",
        ThreadTitles.fromFirstMessage("Check x*y*z and x**2 + y**2"));
    assertEquals(
        "Fix a*b*c and __init__.py and foo_bar",
        ThreadTitles.fromFirstMessage("Fix `a*b*c` and `__init__.py` and `foo_bar`"));
    assertEquals(
        "Keep [label](url) and <@id> verbatim",
        ThreadTitles.fromFirstMessage("Keep `[label](url)` and `<@id>` verbatim"));
    assertEquals("use foo", ThreadTitles.fromFirstMessage("[use `foo`](https://example.com)"));
    assertEquals("foobar", ThreadTitles.fromFirstMessage("[**foo**](https://example.com)bar"));
    assertEquals(
        "Nested quote", ThreadTitles.fromFirstMessage("> ".repeat(4_000) + "Nested quote"));
    assertEquals(
        "Unmatched **bold and *italic",
        ThreadTitles.fromFirstMessage("Unmatched **bold and *italic"));
    assertEquals("10 * 20 = 200", ThreadTitles.fromFirstMessage("10 * 20 = 200"));
    assertEquals(
        "See [TODO] in PR 822",
        ThreadTitles.fromFirstMessage("See [TODO] in [PR 822](https://github.com/x/y)"));
    assertEquals(
        "See [TODO] in logo",
        ThreadTitles.fromFirstMessage("See [TODO] in ![logo](https://x/a.png)"));
    assertEquals(
        "logo in wiki",
        ThreadTitles.fromFirstMessage(
            "![logo](https://x/a.png) in [wiki](https://en.wikipedia.org/wiki/Foo_(bar))"));

    var startNanos = System.nanoTime();
    assertEquals("", ThreadTitles.fromFirstMessage("[".repeat(15_998) + "]("));
    assertEquals("[a](".repeat(15), ThreadTitles.fromFirstMessage("[a](".repeat(4_000)));
    assertEquals("", ThreadTitles.fromFirstMessage("\u3000".repeat(8_000) + "<@a>".repeat(2_000)));
    assertEquals("", ThreadTitles.fromFirstMessage("*".repeat(8_000) + "a" + "`".repeat(8_000)));
    assertFalse(ThreadTitles.fromFirstMessage("*a ".repeat(4_000) + "`b ".repeat(4_000)).isEmpty());
    var distinctTicks = new StringBuilder();
    for (var k = 1; k <= 150; k++) {
      distinctTicks.append("`".repeat(k)).append('a');
    }
    assertFalse(ThreadTitles.fromFirstMessage(distinctTicks.toString()).isEmpty());
    var elapsedMs = (System.nanoTime() - startNanos) / 1_000_000L;
    assertTrue(elapsedMs < 500L, "Expected linear parsing (<500ms), took " + elapsedMs + "ms");
  }

  @Test
  void cleanStoredMarkdownTitlesOnceRewritesOnlyLegacyDerivedTitlesAndPreservesHumanTitles() {
    var derived =
        threads
            .createThread(
                ada,
                channelId,
                "c-as1-derived",
                "**Morning briefing (Dec 30):** Nothing has changed",
                "**Morning briefing (Dec 30):** Nothing has changed today.",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    var humanTyped =
        threads
            .createThread(
                ada,
                channelId,
                "c-as1-human",
                "**Pinned** human title",
                "Some completely different first message",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    var mathTitle =
        threads
            .createThread(
                ada,
                channelId,
                "c-as1-math",
                null,
                "2*3 and 4*5 math check",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();

    var legacyDerived =
        ThreadTitles.fromFirstMessageLegacy(
            "**Morning briefing (Dec 30):** Nothing has changed today.");
    db.execute("UPDATE threads SET title = ?2 WHERE id = ?1", derived.id(), legacyDerived);
    assertTrue(threads.thread(ada, derived.id()).value().title().contains("**"));

    assertEquals(1, ThreadTitles.cleanStoredMarkdownTitlesOnce(db, NOW));
    assertEquals(
        "Morning briefing (Dec 30): Nothing has changed today.",
        threads.thread(ada, derived.id()).value().title());
    assertEquals("**Pinned** human title", threads.thread(ada, humanTyped.id()).value().title());
    assertEquals("2*3 and 4*5 math check", threads.thread(ada, mathTitle.id()).value().title());

    var hits =
        SearchStore.search(
                db, streamLog, ada, "briefing", SearchStore.Scope.THREADS, channelId, 10, null)
            .value();
    assertEquals(List.of(derived.id()), hits.threads().stream().map(h -> h.id()).toList());

    assertEquals(0, ThreadTitles.cleanStoredMarkdownTitlesOnce(db, NOW.plusSeconds(60)));
  }

  @Test
  void cutsLongTitlesAtWordBoundaryAroundSixtyCharsWithoutSplittingSurrogates() {
    var sentence =
        "Please investigate why every scheduled morning briefing in stead shares one title";
    var derived = ThreadTitles.fromFirstMessage(sentence);
    assertTrue(derived.length() <= ThreadTitles.MAX_DERIVED_CHARS, derived);
    assertEquals("Please investigate why every scheduled morning briefing in", derived);

    var trailingComma =
        "Investigate the flaky slowloris timeout in company socket, and then confirm CI";
    assertEquals(
        "Investigate the flaky slowloris timeout in company socket",
        ThreadTitles.fromFirstMessage(trailingComma));

    var unspacedEmoji = "a".repeat(59) + "\uD83D\uDE00" + "tail";
    assertEquals("a".repeat(59), ThreadTitles.fromFirstMessage(unspacedEmoji));
  }

  @Test
  void untitledThreadCreationDerivesTitleRespectsExplicitTitleAndKeepsReplayIdempotent() {
    var untitled =
        threads.createThread(
            ada,
            channelId,
            "c-untitled",
            null,
            "<@claude-code> Ship hello world artifact\nExtra context",
            ThreadStore.Visibility.CHANNEL,
            List.of("claude-code"));
    assertEquals("Ship hello world artifact", untitled.value().title());

    // Replay with blank title under same client_id is idempotent.
    var replayed =
        threads.createThread(
            ada,
            channelId,
            "c-untitled",
            "   ",
            "<@claude-code> Ship hello world artifact\nExtra context",
            ThreadStore.Visibility.CHANNEL,
            List.of("claude-code"));
    assertFalse(replayed.created());
    assertEquals(untitled.value().id(), replayed.value().id());
    assertEquals("Ship hello world artifact", replayed.value().title());

    // Replay with a different explicit title conflicts.
    assertThrows(
        MessagingConflictException.class,
        () ->
            threads.createThread(
                ada,
                channelId,
                "c-untitled",
                "Different title",
                "<@claude-code> Ship hello world artifact\nExtra context",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code")));

    // Explicit person-given title is preserved verbatim.
    var named =
        threads.createThread(
            ada,
            channelId,
            "c-named",
            "My Explicit Name",
            "First message text is ignored when a person named the thread",
            ThreadStore.Visibility.CHANNEL,
            List.of());
    assertEquals("My Explicit Name", named.value().title());

    // Blank title exceeding TITLE_MAX is still rejected by requireTitle.
    assertThrows(
        IllegalArgumentException.class,
        () ->
            threads.createThread(
                ada,
                channelId,
                "c-too-long",
                " ".repeat(MessagingLimits.TITLE_MAX + 1),
                "hello",
                ThreadStore.Visibility.CHANNEL,
                List.of()));

    // Mention-only first message stays untitled ("") rather than using agent name.
    var mentionOnly =
        threads.createThread(
            ada,
            channelId,
            "c-mention-only",
            "",
            "<@claude-code>",
            ThreadStore.Visibility.CHANNEL,
            List.of("claude-code"));
    assertEquals("", mentionOnly.value().title());
  }

  @Test
  void clearingTitleViaRenameIsNeverOverwrittenEvenBeforeAnyTextMessage() {
    // 1. Standard thread cleared after creation stays "".
    var created =
        threads
            .createThread(
                ada,
                channelId,
                "c-clear",
                null,
                "Initial topic for testing",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    assertEquals("Initial topic for testing", created.title());
    assertEquals(
        "", ThreadRename.rename(threads, ada, created.id(), null).value().thread().title());
    messages.postMessage(
        ada,
        created.id(),
        "m-2",
        "Follow-up message must not re-title a cleared thread",
        ThreadMessages.ReplyWhen.NOW,
        List.of());
    assertEquals("", threads.thread(ada, created.id()).value().title());

    // 2. Proactive untitled thread explicitly cleared to "" before any text message also stays "".
    var proactive =
        threads.createProactiveThread(ada, channelId, "", ThreadStore.Visibility.CHANNEL, null);
    assertEquals(
        "", ThreadRename.rename(threads, ada, proactive.id(), null).value().thread().title());
    messages.postMessage(
        ada,
        proactive.id(),
        "m-first-after-clear",
        "Must never overwrite an explicitly cleared proactive thread",
        ThreadMessages.ReplyWhen.NOW,
        List.of());
    assertEquals("", threads.thread(ada, proactive.id()).value().title());

    // 3. Private switch thread (seq=1 is kind='note', zero 'text' rows) cleared to "" stays "".
    var priv =
        ThreadCreation.openPrivate(
            db, streamLog, ada, channelId, "try", "Opened workspace.", null, NOW);
    assertEquals("", ThreadRename.rename(threads, ada, priv.id(), null).value().thread().title());
    messages.postMessage(
        ada,
        priv.id(),
        "m-priv-1",
        "Must never overwrite a cleared private note-only thread",
        ThreadMessages.ReplyWhen.NOW,
        List.of());
    assertEquals("", threads.thread(ada, priv.id()).value().title());
  }

  @Test
  void newThreadRoutineLeavesProactiveThreadUntitledUntilFirstAgentTextReplyAndSyncsFts() {
    var wakes = new WakeStore(db, clock);
    var runner =
        new RoutineRunner(
            routines,
            threads,
            messages,
            new ThreadAgents(db, streamLog),
            (tid, author, nowFlag) -> {},
            wakes,
            clock);
    var routine =
        routines
            .create(
                ada,
                new CreateSpec(
                    "chief-of-staff",
                    "Chief of Staff",
                    "Morning ops",
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    channelId,
                    ada,
                    "claude-code",
                    "Review open tasks and post a morning briefing.",
                    ThreadMode.NEW_THREAD,
                    500L,
                    ApprovalPolicy.ASK_OUTBOUND),
                true)
            .value()
            .routine();

    var claimedRun = routines.claimManual(ada, routine.id(), true, NOW).orElseThrow();
    var threadId = runner.execute(claimedRun, null);
    assertNotNull(threadId);

    // New-thread routine starts untitled (never "Chief of Staff").
    assertEquals("", threads.thread(ada, threadId).value().title());

    // Claim the wake and run a turn; RoutineWokeNote writes seq=1 (kind=note),
    // and the agent reply writes seq=2 (kind=text), which derives the title and emits
    // thread.changed.
    var wake = wakes.claimNext("worker-1", Duration.ofMinutes(1)).orElseThrow();
    openChat("sess-1", threadId);
    var claimed =
        turns.claimProactive(threadId, "claude-code", "sess-1", wake.id(), "api_key").orElseThrow();
    var beforeClose = streamLog.position();
    turns.closedDirectTurn(
        threadId,
        claimed.turn(),
        wake.id(),
        "sess-1",
        "# Monday Ops: 2 blockers and 1 approval waiting\nFull details here.",
        1L,
        null,
        NOW);

    // Verify seq=1 is the routine_woke note and seq=2 is the agent text reply.
    var kinds =
        db.query(
            "SELECT seq, kind FROM messages WHERE thread_id = ?1 ORDER BY seq ASC",
            row -> row.integer(0) + ":" + row.text(1),
            threadId);
    assertEquals(List.of("1:note", "2:text", "3:steps"), kinds);

    var expectedTitle = "Monday Ops: 2 blockers and 1 approval waiting";
    assertEquals(expectedTitle, threads.thread(ada, threadId).value().title());

    // Verify FTS5 threads_fts synced automatically via threads_fts_au trigger.
    var searchHits =
        SearchStore.search(
                db, streamLog, ada, "Monday", SearchStore.Scope.THREADS, channelId, 10, null)
            .value();
    assertEquals(List.of(threadId), searchHits.threads().stream().map(h -> h.id()).toList());

    // Verify thread.changed carried the derived title.
    var changedTitles =
        db.query(
            "SELECT payload FROM stream_events WHERE seq > ?1 AND type = 'thread.changed'",
            row -> {
              var map = YamlUtil.parseMap(row.text(0));
              @SuppressWarnings("unchecked")
              var obj = (Map<String, Object>) map.get("object");
              return String.valueOf(obj.get("title"));
            },
            beforeClose);
    assertEquals(List.of(expectedTitle), changedTitles);

    // A second message must NOT overwrite the title.
    messages.postMessage(
        ada, threadId, "m-3", "Follow up question", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(expectedTitle, threads.thread(ada, threadId).value().title());
  }

  @Test
  void sessionBackedClosedTurnAutoTitlesProactiveThreadAndEmitsThreadChangedBeforeInboxChanged() {
    var proactive =
        threads.createProactiveThread(
            ada, channelId, "", ThreadStore.Visibility.CHANNEL, "claude-code");
    var tasks = new TaskStore(db, streamLog, clock);
    tasks.put(ada, proactive.id(), new TaskStore.Change(null, null, bob, null, null, null));
    openChat("sess-open", proactive.id());
    turns
        .claimProactive(proactive.id(), "claude-code", "sess-open", "wake-open", "api_key")
        .orElseThrow();
    var firstItem =
        chats.append(
            "sess-open", "text", "{\"text\":\"Deployment ready\",\"new_paragraph\":true}", NOW);
    var endItem = chats.append("sess-open", "turn_ended", "{}", NOW);
    turns.opened("sess-open", firstItem, NOW);
    var before = streamLog.position();
    turns.closed("sess-open", endItem, null, NOW, null);

    assertEquals("Deployment ready", threads.thread(ada, proactive.id()).value().title());
    var eventTypes =
        db.query(
            "SELECT type FROM stream_events WHERE seq > ?1"
                + " AND type IN ('message.added', 'thread.changed', 'inbox.changed')"
                + " ORDER BY seq ASC",
            row -> row.text(0),
            before);
    assertEquals(List.of("message.added", "thread.changed", "inbox.changed"), eventTypes);
  }

  @Test
  void reuseThreadRoutineKeepsRoutineNameEvenWhenDeskThreadIdWasCleared() {
    var wakes = new WakeStore(db, clock);
    var runner =
        new RoutineRunner(
            routines,
            threads,
            messages,
            new ThreadAgents(db, streamLog),
            (tid, author, nowFlag) -> {},
            wakes,
            clock);
    var routine =
        routines
            .create(
                ada,
                new CreateSpec(
                    "ops-desk",
                    "Ops Desk",
                    "Pinned desk",
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    channelId,
                    ada,
                    "claude-code",
                    "Stand by.",
                    ThreadMode.REUSE_THREAD,
                    500L,
                    ApprovalPolicy.ASK_OUTBOUND),
                true)
            .value()
            .routine();
    assertNotNull(routine.threadId());
    assertEquals("Ops Desk", threads.thread(ada, routine.threadId()).value().title());

    // Simulate desk thread deletion (ON DELETE SET NULL leaves routines.thread_id = NULL).
    db.execute("UPDATE routines SET thread_id = NULL WHERE id = ?1", routine.id());
    var claimedRun = routines.claimManual(ada, routine.id(), true, NOW).orElseThrow();
    var recreatedThreadId = runner.execute(claimedRun, null);
    assertNotNull(recreatedThreadId);
    assertEquals("Ops Desk", threads.thread(ada, recreatedThreadId).value().title());
  }

  @Test
  void firstHumanMessageInEmptyUntitledProactiveThreadAutoTitlesAndEmitsThreadChanged() {
    var proactive =
        threads.createProactiveThread(ada, channelId, "", ThreadStore.Visibility.CHANNEL, null);
    assertEquals("", proactive.title());

    var before = streamLog.position();
    messages.postMessage(
        ada,
        proactive.id(),
        "m-first",
        "Check whether Caddy is forwarding AASA",
        ThreadMessages.ReplyWhen.NOW,
        List.of());

    assertEquals(
        "Check whether Caddy is forwarding AASA",
        threads.thread(ada, proactive.id()).value().title());
    var changedCount =
        db.queryOne(
                "SELECT COUNT(*) FROM stream_events WHERE seq > ?1 AND thread_id = ?2"
                    + " AND type = 'thread.changed'",
                row -> row.integer(0),
                before,
                proactive.id())
            .orElse(0L);
    assertEquals(1L, changedCount);
  }

  private void openChat(String sessionId, String threadId) {
    chats.open(
        new ChatStore.Chat(
            sessionId,
            ada,
            DefaultCompanyTemplate.PROJECT,
            "main",
            "claude-code",
            "default",
            false,
            null,
            false,
            false,
            0,
            NOW,
            null,
            threadId));
  }
}
