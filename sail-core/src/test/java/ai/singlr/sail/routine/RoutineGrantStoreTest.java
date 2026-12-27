/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.store.ApprovalDetail;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.RoutineWokeNote;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.WakeStore;
import java.nio.file.Path;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Unit tests for {@link RoutineGrantStore} (K3d) and {@link ApprovalDetail} (K3a/K3e/K3f). */
class RoutineGrantStoreTest {

  private static final Instant T0 = Instant.parse("2026-12-20T09:00:00Z");

  @TempDir Path dir;
  private Sqlite db;
  private StreamLog streamLog;
  private AtomicReference<Instant> clock;
  private RoutineStore routines;
  private RoutineGrantStore grants;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages messages;
  private String adaId;
  private String bobId;
  private String carolId;
  private String opsChannelId;
  private String salesChannelId;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(dir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    streamLog = new StreamLog(db, (event, audience) -> {});
    clock = new AtomicReference<>(T0);
    var fdes = new FdeStore(db);
    adaId = fdes.add("ada", "Ada Lovelace", "ada@standardapplied.com", "admin").id();
    bobId = fdes.add("bob", "Bob", "bob@standardapplied.com", "member").id();
    carolId = fdes.add("carol", "Carol", "carol@standardapplied.com", "member").id();
    channels = new ChannelStore(db, streamLog);
    threads = new ThreadStore(db, streamLog);
    messages = new ThreadMessages(db, streamLog);
    routines = new RoutineStore(db, clock::get);
    grants = new RoutineGrantStore(db, clock::get);
    opsChannelId = channels.createChannel(adaId, "ch-ops", "ops").value().id();
    channels.addMember(adaId, opsChannelId, bobId);
    salesChannelId = channels.createChannel(adaId, "ch-sales", "sales").value().id();
    channels.addMember(adaId, salesChannelId, bobId);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void grantLifecycleIdempotencyAndAccessControls() {
    var routine =
        routines
            .create(
                bobId,
                new CreateSpec(
                    "cos",
                    "Chief of Staff",
                    "",
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    opsChannelId,
                    bobId,
                    "claude-code",
                    "Check status.",
                    ThreadMode.REUSE_THREAD,
                    200L,
                    ApprovalPolicy.ASK_OUTBOUND),
                false)
            .value()
            .routine();

    // K3h: eager desk thread created on REUSE_THREAD routine creation.
    assertNotNull(routine.threadId());
    var desk = threads.thread(bobId, routine.threadId()).value();
    assertNotNull(desk.routine());
    assertEquals(routine.id(), desk.routine().id());
    assertEquals("cos", desk.routine().slug());
    assertEquals("Chief of Staff", desk.routine().name());

    assertFalse(
        grants.hasGrant(routine.id(), salesChannelId, RoutineGrantStore.ACTION_POST_MESSAGE));
    assertFalse(grants.hasGrant("", salesChannelId, RoutineGrantStore.ACTION_POST_MESSAGE));
    assertThrows(
        IllegalArgumentException.class,
        () -> grants.grant(routine.id(), salesChannelId, "spawn_thread", bobId));

    var g1 =
        grants.grant(routine.id(), salesChannelId, RoutineGrantStore.ACTION_POST_MESSAGE, bobId);
    var g1Again =
        grants.grant(routine.id(), salesChannelId, RoutineGrantStore.ACTION_POST_MESSAGE, bobId);
    assertEquals(g1.id(), g1Again.id());
    assertEquals("sales", g1.channelName());
    assertTrue(
        grants.hasGrant(routine.id(), salesChannelId, RoutineGrantStore.ACTION_POST_MESSAGE));

    var g2 = grants.grant(routine.id(), opsChannelId, RoutineGrantStore.ACTION_POST_MESSAGE, bobId);
    var listed = grants.listForPerson(adaId, routine.id()).value();
    assertEquals(2, listed.size());

    // Non-member cannot see routine or grants.
    assertThrows(
        MessagingNotFoundException.class, () -> grants.listForPerson(carolId, routine.id()));
    // Member who is not owner and not admin cannot delete grants.
    assertThrows(
        MessagingRefusedException.class, () -> grants.delete(adaId, routine.id(), g1.id(), false));
    // Missing grant id returns 404.
    assertThrows(
        MessagingNotFoundException.class,
        () -> grants.delete(bobId, routine.id(), "00000000-0000-7000-8000-000000000999", false));

    // Owner deletes one grant by id.
    grants.delete(bobId, routine.id(), g1.id(), false);
    assertFalse(
        grants.hasGrant(routine.id(), salesChannelId, RoutineGrantStore.ACTION_POST_MESSAGE));
    assertTrue(grants.hasGrant(routine.id(), opsChannelId, RoutineGrantStore.ACTION_POST_MESSAGE));

    // Admin deletes matching by channel_id, then all remaining.
    grants.grant(routine.id(), salesChannelId, RoutineGrantStore.ACTION_POST_MESSAGE, bobId);
    assertEquals(1, grants.deleteMatching(adaId, routine.id(), salesChannelId, true).value());
    assertFalse(
        grants.hasGrant(routine.id(), salesChannelId, RoutineGrantStore.ACTION_POST_MESSAGE));
    assertTrue(grants.hasGrant(routine.id(), opsChannelId, RoutineGrantStore.ACTION_POST_MESSAGE));
    assertEquals(1, grants.deleteMatching(bobId, routine.id(), null, false).value());
    assertTrue(grants.listForPerson(bobId, routine.id()).value().isEmpty());
  }

  @Test
  void routineWokeNoteIsIdempotentAndSkipsFollowUpWakes() {
    var wakes = new WakeStore(db, clock::get);
    var routine =
        routines
            .create(
                adaId,
                new CreateSpec(
                    "monitor",
                    "Prod Monitor",
                    "",
                    true,
                    TriggerKind.SCHEDULE,
                    "0 8 * * 1-5",
                    "UTC",
                    opsChannelId,
                    adaId,
                    "claude-code",
                    "Check prod.",
                    ThreadMode.REUSE_THREAD,
                    200L,
                    ApprovalPolicy.ASK_OUTBOUND),
                true)
            .value()
            .routine();
    var threadId = routine.threadId();

    var payload = new LinkedHashMap<String, Object>();
    payload.put("routine_id", routine.id());
    payload.put("run_id", "run-1");
    payload.put("trigger_kind", "schedule");
    payload.put("trigger_label", "0 8 * * 1-5 UTC");
    var wake =
        wakes
            .enqueue(
                "claude-code",
                threadId,
                WakeStore.TriggerKind.SCHEDULE,
                "routine:" + routine.id() + ":" + threadId,
                YamlUtil.dumpJson(payload),
                T0,
                3)
            .wake();

    boolean inserted =
        db.transaction(
            () ->
                RoutineWokeNote.ensureInTx(
                    db, streamLog, threadId, "claude-code", wake.id() + "#1", T0));
    assertTrue(inserted);
    boolean duplicate =
        db.transaction(
            () ->
                RoutineWokeNote.ensureInTx(
                    db, streamLog, threadId, "claude-code", wake.id() + "#1", T0.plusSeconds(1)));
    assertFalse(duplicate, "woke note must be idempotent per run");

    // Follow-up ask_answered and child_settled wakes must never write routine_woke notes.
    var askWake =
        wakes
            .enqueue(
                "claude-code",
                threadId,
                WakeStore.TriggerKind.EVENT,
                "ask_answered:" + threadId,
                YamlUtil.dumpJson(Map.of("routine_id", routine.id(), "run_id", "run-2")),
                T0.plusSeconds(2),
                3)
            .wake();
    var childWake =
        wakes
            .enqueue(
                "claude-code",
                threadId,
                WakeStore.TriggerKind.CHILD_SETTLED,
                "child_settled:child-1",
                YamlUtil.dumpJson(Map.of("routine_id", routine.id(), "run_id", "run-3")),
                T0.plusSeconds(3),
                3)
            .wake();
    assertFalse(
        db.transaction(
            () ->
                RoutineWokeNote.ensureInTx(
                    db, streamLog, threadId, "claude-code", askWake.id() + "#1", T0)));
    assertFalse(
        db.transaction(
            () ->
                RoutineWokeNote.ensureInTx(
                    db, streamLog, threadId, "claude-code", childWake.id() + "#1", T0)));

    var page = messages.messages(adaId, threadId, null, 20).value().messages();
    assertEquals(1, page.size());
    var note = page.getFirst();
    assertEquals(ThreadMessages.MessageKind.NOTE, note.kind());
    assertEquals("Woke on schedule, 0 8 * * 1-5 UTC", note.text());
    var detail = YamlUtil.parseMap(note.detail());
    assertEquals("routine_woke", detail.get("reason"));
    assertEquals(routine.id(), detail.get("routine_id"));
    assertEquals("run-1", detail.get("run_id"));
    assertEquals("schedule", detail.get("trigger_kind"));
    assertEquals("0 8 * * 1-5 UTC", detail.get("trigger_label"));

    // Helper edge cases for ApprovalDetail.
    assertEquals("Woke on webhook", RoutineWokeNote.text("webhook", null));
    assertEquals("Woke on manual", RoutineWokeNote.text("manual", null));
    assertEquals("Woke on event", RoutineWokeNote.text("event", null));
    assertEquals(
        Optional.of(routine.id()),
        ApprovalDetail.pausedRoutineId(
            ApprovalDetail.agentPausedDetailJson(routine.id(), routine.name(), 3, "Boom")));
    assertEquals(Optional.empty(), ApprovalDetail.pausedRoutineId(null));
    assertEquals(Optional.empty(), ApprovalDetail.pausedRoutineId("not-json"));
    assertNotNull(DateTimeUtils.format(T0));
  }

  @Test
  void routineUpdateAndDeleteKeepDeskThreadAndPausedInboxConsistent() {
    var created =
        routines
            .create(
                bobId,
                new CreateSpec(
                    "switcher",
                    "Switcher",
                    "",
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    opsChannelId,
                    bobId,
                    "claude-code",
                    "Check.",
                    ThreadMode.NEW_THREAD,
                    200L,
                    ApprovalPolicy.ASK_OUTBOUND),
                false)
            .value()
            .routine();
    assertEquals(null, created.threadId());

    // Switching NEW_THREAD -> REUSE_THREAD eagerly creates a desk thread.
    var reused =
        routines
            .update(
                bobId,
                created.id(),
                new RoutineTypes.UpdateSpec(
                    "Switcher Renamed",
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    ThreadMode.REUSE_THREAD,
                    null,
                    null),
                false)
            .value();
    assertNotNull(reused.threadId());
    var desk1 = threads.thread(bobId, reused.threadId()).value();
    assertEquals("Switcher Renamed", desk1.title());
    assertEquals(created.id(), desk1.routine().id());

    // Renaming updates desk thread title and routine name together.
    var renamed =
        routines
            .update(
                bobId,
                created.id(),
                new RoutineTypes.UpdateSpec(
                    "Switcher V2",
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null),
                false)
            .value();
    assertEquals(reused.threadId(), renamed.threadId());
    assertEquals("Switcher V2", threads.thread(bobId, renamed.threadId()).value().title());

    // Moving to #sales creates a new desk thread in #sales and detaches the old desk thread.
    var moved =
        routines
            .update(
                bobId,
                created.id(),
                new RoutineTypes.UpdateSpec(
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    salesChannelId,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null),
                false)
            .value();
    assertNotNull(moved.threadId());
    assertFalse(moved.threadId().equals(reused.threadId()));
    assertEquals(null, threads.thread(bobId, reused.threadId()).value().routine());
    assertEquals(created.id(), threads.thread(bobId, moved.threadId()).value().routine().id());

    // Deleting the routine resolves any open agent_paused item and clears thread.routine.
    var inbox = new ai.singlr.sail.store.InboxStore(db, streamLog, clock::get);
    routines.recordHardFailure(created.id(), "Crash", 1);
    inbox.postAgentPaused(
        bobId, moved.threadId(), created.id(), "Switcher V2", 1, "Crash", "Paused.");
    assertEquals(1, inbox.page(bobId, null, 20).value().items().size());
    routines.delete(bobId, created.id(), false);
    assertEquals(0, inbox.page(bobId, null, 20).value().items().size());
    assertEquals(null, threads.thread(bobId, moved.threadId()).value().routine());
  }

  @Test
  void createForPersonGrantsKnowledgeReadIdempotentlyAndEnforcesMembership() {
    var routine =
        routines
            .create(
                bobId,
                new CreateSpec(
                    "analyst",
                    "Analyst",
                    "",
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    opsChannelId,
                    bobId,
                    "claude-code",
                    "Analyze deals.",
                    ThreadMode.NEW_THREAD,
                    200L,
                    ApprovalPolicy.AUTO),
                false)
            .value()
            .routine();

    // Non-owner non-admin refused.
    assertThrows(
        MessagingRefusedException.class,
        () ->
            grants.createForPerson(
                adaId,
                routine.id(),
                salesChannelId,
                RoutineGrantStore.ACTION_KNOWLEDGE_READ,
                false));
    // Non-member of target channel refused even if owner/admin.
    var secretChannelId = channels.createChannel(carolId, "ch-secret", "secret").value().id();
    assertThrows(
        MessagingRefusedException.class,
        () ->
            grants.createForPerson(
                bobId,
                routine.id(),
                secretChannelId,
                RoutineGrantStore.ACTION_KNOWLEDGE_READ,
                false));
    // Unsupported action refused.
    assertThrows(
        IllegalArgumentException.class,
        () ->
            grants.createForPerson(bobId, routine.id(), salesChannelId, "knowledge_write", false));
    // Invisible routine returns 404.
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            grants.createForPerson(
                carolId,
                routine.id(),
                secretChannelId,
                RoutineGrantStore.ACTION_KNOWLEDGE_READ,
                false));

    // Owner grants knowledge_read on salesChannelId -> created=true, emits foundations.changed.
    var beforeSeq = streamLog.position();
    var first =
        grants
            .createForPerson(
                bobId,
                routine.slug(),
                salesChannelId,
                RoutineGrantStore.ACTION_KNOWLEDGE_READ,
                false)
            .value();
    assertTrue(first.created());
    assertEquals(RoutineGrantStore.ACTION_KNOWLEDGE_READ, first.grant().action());
    assertEquals(salesChannelId, first.grant().channelId());
    assertEquals("sales", first.grant().channelName());
    assertTrue(streamLog.position() > beforeSeq);

    // Idempotent second call -> created=false, same id, no new stream event.
    var midSeq = streamLog.position();
    var second =
        grants
            .createForPerson(
                bobId, routine.id(), salesChannelId, RoutineGrantStore.ACTION_KNOWLEDGE_READ, false)
            .value();
    assertFalse(second.created());
    assertEquals(first.grant().id(), second.grant().id());
    assertEquals(midSeq, streamLog.position());
    assertTrue(
        grants.hasGrant(routine.id(), salesChannelId, RoutineGrantStore.ACTION_KNOWLEDGE_READ));

    // Archived channel cannot be newly granted.
    channels.addMember(carolId, secretChannelId, bobId);
    db.execute(
        "UPDATE channels SET archived_at = ?1 WHERE id = ?2", T0.toEpochMilli(), secretChannelId);
    assertThrows(
        MessagingRefusedException.class,
        () ->
            grants.createForPerson(
                bobId,
                routine.id(),
                secretChannelId,
                RoutineGrantStore.ACTION_KNOWLEDGE_READ,
                true));
  }
}
