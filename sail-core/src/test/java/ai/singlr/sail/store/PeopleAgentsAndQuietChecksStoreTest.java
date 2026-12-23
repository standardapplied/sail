/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.routine.RoutineTypes;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Store-level verification for Section O (O1–O5, O7): quiet-check folding ({@code quiet_before}),
 * paused company agents with desk/schedule metadata, visible {@code working_threads} counts, coarse
 * throttled person presence ({@code last_active_at}), and default-template {@code computer.changed}
 * preserving {@code changed_files} and {@code runner_*}.
 */
class PeopleAgentsAndQuietChecksStoreTest {

  private static final Instant START = Instant.parse("2026-12-23T10:00:30Z");

  private Sqlite db;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private FdeStore fdes;
  private Clock savedClock;
  private AtomicReference<Instant> now;
  private String ada;
  private String bob;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    now = new AtomicReference<>(START);
    DateTimeUtils.clock = Clock.fixed(START, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    ada = fdes.add("ada", "Ada Lovelace", "ada@example.com", "admin").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void o1QuietChecksFoldOntoRoutineWokeNoteAndDeskThreadRoutineRef() {
    var ch = channels.createChannel(ada, "c-o1", "ops").value();
    var routines = new RoutineStore(db, now::get);
    var created =
        routines
            .create(
                ada,
                new RoutineTypes.CreateSpec(
                    "deal-chief",
                    "Chief of Staff",
                    "Daily review",
                    true,
                    RoutineTypes.TriggerKind.SCHEDULE,
                    "0 8 * * 1-5",
                    "UTC",
                    ch.id(),
                    ada,
                    "claude-code",
                    "Check deals.",
                    RoutineTypes.ThreadMode.REUSE_THREAD,
                    500L,
                    RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                    null,
                    true,
                    RoutineTypes.RuntimeKind.HARNESS,
                    null,
                    RoutineTypes.CloakMode.INHERIT,
                    null,
                    0L),
                true)
            .value()
            .routine();
    var deskId = created.threadId();
    assertNotNull(deskId);

    // Initially zero quiet checks: quiet_before omitted, and a loud wake with 0 prior quiet runs
    // succeeds cleanly without throwing or adding quiet_before.
    var initial = threads.thread(ada, deskId).value();
    assertEquals(0, initial.routine().quietBeforeCount());
    assertNull(initial.routine().quietBeforeSince());

    var r0 = routines.claimTriggered(created.id(), "schedule", false, START).orElseThrow();
    routines.attachThread(r0.run().id(), created.id(), deskId, false);
    assertNull(
        db.transaction(() -> QuietChecks.beforeRunInTx(db, created.id(), r0.run().id())),
        "zero prior quiet runs returns null cleanly without throwing");
    routines.finishTurnForThread(deskId, 0L, "subscription", true, START.plusSeconds(1));

    // Two quiet runs: noop at T+60s (ended T+65s) and skipped_precheck at T+120s (ended T+121s).
    var t1 = START.plusSeconds(60);
    var r1 = routines.claimTriggered(created.id(), "schedule", false, t1).orElseThrow();
    routines.attachThread(r1.run().id(), created.id(), deskId, false);
    routines.finishTurnForThread(deskId, 0L, "subscription", false, t1.plusSeconds(5));

    var t2 = START.plusSeconds(120);
    var r2 = routines.claimTriggered(created.id(), "schedule", false, t2).orElseThrow();
    routines.attachThread(r2.run().id(), created.id(), deskId, false);
    routines.completeActiveRun(
        r2.run().id(),
        RoutineTypes.RunStatus.SKIPPED_PRECHECK,
        0L,
        "Nothing new",
        null,
        t2.plusSeconds(1));

    var afterQuiet = threads.thread(ada, deskId).value();
    assertEquals(2, afterQuiet.routine().quietBeforeCount());
    assertEquals(t1.plusSeconds(5), afterQuiet.routine().quietBeforeSince());
    assertEquals("skipped_precheck", afterQuiet.routine().lastRunStatus());

    // Third run wakes loud: RoutineWokeNote folds those 2 quiet runs onto the note AND clears
    // thread.routine.quiet_before immediately (via woke_at) even while the run is still active!
    var t3 = START.plusSeconds(180);
    var r3 = routines.claimTriggered(created.id(), "schedule", false, t3).orElseThrow();
    routines.attachThread(r3.run().id(), created.id(), deskId, false);
    var wakes = new WakeStore(db, now::get);
    var wake =
        wakes
            .enqueue(
                "claude-code",
                deskId,
                WakeStore.TriggerKind.SCHEDULE,
                "routine:" + created.id() + ":" + deskId,
                YamlUtil.dumpJson(
                    Map.of(
                        "routine_id",
                        created.id(),
                        "run_id",
                        r3.run().id(),
                        "trigger_kind",
                        "schedule",
                        "trigger_label",
                        "weekdays 08:00")),
                t3,
                3)
            .wake();
    var beforePos = log.position();
    var wrote =
        db.transaction(
            () ->
                RoutineWokeNote.ensureInTx(
                    db, log, deskId, "claude-code", wake.id() + "#1", t3.plusSeconds(2)));
    assertTrue(wrote);

    // Verify note detail carries quiet_before: { count: 2, since: t1+5s }.
    var msgs = new ThreadMessages(db, log).messages(ada, deskId, null, 20).value().messages();
    assertEquals(1, msgs.size());
    var noteWire = MessagingObjects.messageObject(msgs.getFirst());
    @SuppressWarnings("unchecked")
    var noteQuiet = (Map<String, Object>) noteWire.get("quiet_before");
    assertNotNull(noteQuiet);
    assertEquals(2, ((Number) noteQuiet.get("count")).intValue());
    assertEquals(DateTimeUtils.format(t1.plusSeconds(5)), noteQuiet.get("since"));

    // Verify thread.routine.quiet_before immediately cleared AND thread.changed was broadcast.
    var whileLoudActive = threads.thread(ada, deskId).value();
    assertEquals(0, whileLoudActive.routine().quietBeforeCount());
    assertNull(whileLoudActive.routine().quietBeforeSince());
    var events = log.page(ada, beforePos, log.position());
    assertTrue(
        events.stream().anyMatch(e -> e.type() == StreamLog.EventType.THREAD_CHANGED),
        "folding quiet_before emits thread.changed so desk tail updates live");

    // Finish loud run, then run 1 more quiet run in the SAME millisecond as loud finish to verify
    // UUIDv7 tie-breaking.
    routines.finishTurnForThread(deskId, 0L, "subscription", true, t3.plusSeconds(10));
    var r4 = routines.claimTriggered(created.id(), "schedule", false, t3).orElseThrow();
    routines.attachThread(r4.run().id(), created.id(), deskId, false);
    routines.finishTurnForThread(deskId, 0L, "subscription", false, t3.plusSeconds(20));

    var afterSecondQuiet = threads.thread(ada, deskId).value();
    assertEquals(1, afterSecondQuiet.routine().quietBeforeCount());
    assertEquals(t3.plusSeconds(20), afterSecondQuiet.routine().quietBeforeSince());
  }

  @Test
  void o2O3O4ChannelMembersAndCompanyAgentsCarryPausedStateDeskScheduleAndVisibleWorkingCounts() {
    Acting.system(
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        "name: acme\nagent:\n  type: claude-code\n"
                            + "  install: [claude-code, codex]\n")));
    var ch = channels.createChannel(ada, "c-o2", "ops").value();
    EnvironmentStoreTest.link(db, ch.id(), "acme");
    channels.addMember(ada, ch.id(), bob);

    var routines = new RoutineStore(db, now::get);
    var activeCo =
        routines
            .create(
                ada,
                new RoutineTypes.CreateSpec(
                    "ops-chief",
                    "Ops Chief",
                    "Monitors ops.",
                    true,
                    RoutineTypes.TriggerKind.SCHEDULE,
                    "0 14 * * *",
                    "UTC",
                    ch.id(),
                    ada,
                    "claude-code",
                    "Check ops.",
                    RoutineTypes.ThreadMode.REUSE_THREAD,
                    500L,
                    RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                    null,
                    true,
                    RoutineTypes.RuntimeKind.HARNESS,
                    null,
                    RoutineTypes.CloakMode.INHERIT,
                    null,
                    0L),
                true)
            .value()
            .routine();
    // Add an earlier schedule trigger at 11:00 UTC so effective next_run_at picks 11:00 over 14:00.
    new RoutineTriggerStore(db, now::get)
        .create(
            ada,
            activeCo.id(),
            new RoutineTypes.CreateTriggerSpec(
                RoutineTypes.TriggerRuleKind.SCHEDULE,
                true,
                "0 11 * * *",
                "UTC",
                null,
                null,
                null,
                null,
                null),
            true);

    var pausedCo =
        routines
            .create(
                ada,
                new RoutineTypes.CreateSpec(
                    "eng-lead",
                    "Eng Lead",
                    "Builds releases.",
                    true,
                    RoutineTypes.TriggerKind.SCHEDULE,
                    "0 9 * * 1-5",
                    "UTC",
                    ch.id(),
                    ada,
                    "claude-code",
                    "Check CI.",
                    RoutineTypes.ThreadMode.REUSE_THREAD,
                    500L,
                    RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                    null,
                    true,
                    RoutineTypes.RuntimeKind.HARNESS,
                    null,
                    RoutineTypes.CloakMode.INHERIT,
                    null,
                    0L),
                true)
            .value()
            .routine();
    routines.recordHardFailure(pausedCo.id(), "Container failed to start", 3);
    routines.recordHardFailure(pausedCo.id(), "Container failed to start", 3);
    routines.recordHardFailure(pausedCo.id(), "Container failed to start", 3);

    // Open turns: 1 channel-visible claude-code turn, 1 restricted claude-code turn (ada only!),
    // and 1 proactive turn on ops-chief's desk thread (counts for both claude-code and ops-chief).
    var pubThread =
        threads
            .createThread(
                ada,
                ch.id(),
                "t-pub",
                "Public build",
                "Run tests.",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code"))
            .value();
    var privThread =
        threads
            .createThread(
                ada,
                ch.id(),
                "t-priv",
                "Private note",
                "Secret work.",
                ThreadStore.Visibility.RESTRICTED,
                List.of("claude-code"))
            .value();
    var turns = new TurnStore(db, log);
    var chats = new ChatStore(db);
    for (var pair :
        List.of(
            Map.entry("s-pub", pubThread.id()),
            Map.entry("s-priv", privThread.id()),
            Map.entry("s-desk", activeCo.threadId()))) {
      chats.open(
          new ChatStore.Chat(
              pair.getKey(),
              ada,
              "acme",
              "w-" + pair.getKey(),
              "claude-code",
              "default",
              true,
              "host",
              false,
              false,
              0L,
              START,
              null,
              pair.getValue()));
    }
    turns.claimProactive(pubThread.id(), "claude-code", "s-pub", "w-pub#1", null);
    turns.claimProactive(privThread.id(), "claude-code", "s-priv", "w-priv#1", null);
    turns.claimProactive(activeCo.threadId(), "claude-code", "s-desk", "w-desk#1", null);

    var adaMembers = channels.members(ada, ch.id()).value();
    var bobMembers = channels.members(bob, ch.id()).value();

    // Ada sees all 3 claude-code open turns; Bob sees only 2 (restricted thread hidden!).
    var adaClaude =
        adaMembers.stream().filter(m -> "claude-code".equals(m.id())).findFirst().orElseThrow();
    var bobClaude =
        bobMembers.stream().filter(m -> "claude-code".equals(m.id())).findFirst().orElseThrow();
    assertEquals(3, adaClaude.workingThreads());
    assertEquals(2, bobClaude.workingThreads());

    // Codex has 0 open turns -> omitted on wire.
    var adaCodex =
        adaMembers.stream().filter(m -> "codex".equals(m.id())).findFirst().orElseThrow();
    assertEquals(0, adaCodex.workingThreads());
    assertFalse(MessagingObjects.memberObject(adaCodex).containsKey("working_threads"));

    // Active company agent carries desk thread_id, earlier trigger next_run_at (11:00Z), and
    // working_threads = 1 from its desk thread turn.
    var opsMember =
        adaMembers.stream().filter(m -> activeCo.id().equals(m.id())).findFirst().orElseThrow();
    assertEquals("idle", opsMember.status());
    assertEquals(activeCo.threadId(), opsMember.threadId());
    assertEquals("2026-12-23T11:00:00.000Z", opsMember.nextRunAt());
    assertEquals(1, opsMember.workingThreads());

    // Paused company agent is listed with status="paused", reason, consecutive_failures=3,
    // desk thread_id, and NO next_run_at.
    var pausedMember =
        adaMembers.stream().filter(m -> pausedCo.id().equals(m.id())).findFirst().orElseThrow();
    assertEquals("paused", pausedMember.status());
    assertEquals("Container failed to start", pausedMember.pausedReason());
    assertEquals(3, pausedMember.consecutiveFailures());
    assertEquals(pausedCo.threadId(), pausedMember.threadId());
    assertNull(pausedMember.nextRunAt());
    var pausedWire = MessagingObjects.memberObject(pausedMember);
    assertEquals("paused", pausedWire.get("status"));
    assertEquals("Container failed to start", pausedWire.get("paused_reason"));
    assertEquals(3, pausedWire.get("consecutive_failures"));
    assertEquals(pausedCo.threadId(), pausedWire.get("thread_id"));
    assertFalse(pausedWire.containsKey("next_run_at"));

    // GET /v1/company/agents carries identical desk/schedule/pause metadata.
    var snapshot = VisibleCompanyAgents.snapshot(db, log, ada).value();
    var pausedDetail =
        snapshot.companyAgents().stream()
            .filter(d -> pausedCo.id().equals(d.id()))
            .findFirst()
            .orElseThrow();
    assertEquals("paused", pausedDetail.status());
    assertEquals("Container failed to start", pausedDetail.pausedReason());
    assertEquals(3, pausedDetail.consecutiveFailures());
    assertEquals(pausedCo.threadId(), pausedDetail.threadId());
    assertNull(pausedDetail.nextRunAt());
    var activeDetail =
        snapshot.companyAgents().stream()
            .filter(d -> activeCo.id().equals(d.id()))
            .findFirst()
            .orElseThrow();
    assertEquals(activeCo.threadId(), activeDetail.threadId());
    assertEquals(Instant.parse("2026-12-23T11:00:00Z"), activeDetail.nextRunAt());
  }

  @Test
  void o5PersonPresenceIsMinuteCoarseThrottledSilentAndOmittedWhenLeft() {
    var ch = channels.createChannel(ada, "c-o5", "general").value();
    channels.addMember(ada, ch.id(), bob);

    var presence = new PersonPresence(db, now::get);
    var beforeEvents = log.position();

    // First touch persists truncated to minute (10:00:00Z), emitting zero stream events.
    assertTrue(presence.touch(ada));
    assertEquals(beforeEvents, log.position());

    // Touch within 5 minutes is a zero-SQL in-memory cache hit.
    now.set(START.plus(Duration.ofMinutes(4)));
    var stmtsBefore = db.statements();
    assertFalse(presence.touch(ada));
    assertEquals(stmtsBefore, db.statements(), "cache hit touches zero SQLite statements");

    // After 5 minutes it advances to 10:05:00Z.
    now.set(START.plus(Duration.ofMinutes(5)));
    assertTrue(presence.touch(ada));
    assertEquals(beforeEvents, log.position());

    var members = channels.members(ada, ch.id()).value();
    var adaMember = members.stream().filter(m -> ada.equals(m.id())).findFirst().orElseThrow();
    var bobMember = members.stream().filter(m -> bob.equals(m.id())).findFirst().orElseThrow();
    assertEquals("2026-12-23T10:05:00.000Z", adaMember.lastActiveAt());
    assertNull(bobMember.lastActiveAt());
    assertEquals(
        "2026-12-23T10:05:00.000Z", MessagingObjects.memberObject(adaMember).get("last_active_at"));
    assertFalse(MessagingObjects.memberObject(bobMember).containsKey("last_active_at"));

    // Touch Bob, then remove Bob from the channel: left person omits last_active_at.
    assertTrue(presence.touch(bob));
    channels.removeMember(ada, ch.id(), bob);
    var afterLeave = channels.members(ada, ch.id()).value();
    var leftBob = afterLeave.stream().filter(m -> bob.equals(m.id())).findFirst().orElseThrow();
    assertTrue(leftBob.left());
    assertNull(leftBob.lastActiveAt());
    assertFalse(MessagingObjects.memberObject(leftBob).containsKey("last_active_at"));
  }

  @Test
  void o7DefaultCompanyTemplateUpdateCurrentPreservesChangedFilesAndRunnerOnComputerChanged() {
    Acting.system(
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        "name: "
                            + DefaultCompanyTemplate.PROJECT
                            + "\nagent:\n  type: claude-code\n  install: [claude-code]\n")));
    DefaultCompanyTemplate.register(db, DefaultCompanyTemplate.PROJECT, "v1");
    var ch = channels.createChannel(ada, "c-o7", "ops").value();
    var thread =
        threads
            .createThread(
                ada,
                ch.id(),
                "t-o7",
                "Default box",
                "Start.",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    var runnerId =
        new RunnerStore(db, log, now::get)
            .enroll("cloud-eu-1", RunnerStore.Kind.CLOUD_INCUS, null, 8, ada)
            .value()
            .runner()
            .id();
    db.execute(
        "INSERT INTO thread_computers"
            + " (thread_id, project, workspace, state, template_version, shared, since,"
            + "  attempt, runner_id, changed_files)"
            + " VALUES (?1, ?2, 't-o7-ws', 'running', 'v1', 0, ?3, 1, ?4, 4)",
        thread.id(),
        DefaultCompanyTemplate.PROJECT,
        START,
        runnerId);

    var beforePos = log.position();
    assertTrue(DefaultCompanyTemplate.updateCurrent(db, log, "v2", START.plusSeconds(10)));
    var events = log.page(ada, beforePos, log.position());
    var changed =
        events.stream()
            .filter(e -> e.type() == StreamLog.EventType.COMPUTER_CHANGED)
            .findFirst()
            .orElseThrow();
    @SuppressWarnings("unchecked")
    var obj = (Map<String, Object>) YamlUtil.parseMap(changed.payload()).get("object");
    assertEquals("v2", obj.get("template_current"));
    assertEquals(4, ((Number) obj.get("changed_files")).intValue());
    assertEquals(runnerId, obj.get("runner_id"));
    assertEquals("cloud-eu-1", obj.get("runner_name"));
    assertEquals("cloud_incus", obj.get("runner_kind"));
  }
}
