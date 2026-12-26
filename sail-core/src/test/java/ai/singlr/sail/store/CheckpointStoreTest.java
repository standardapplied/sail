/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Unit tests for {@link CheckpointStore} agent metadata (Y3) and change events (Y2). */
class CheckpointStoreTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private StreamLog streamLog;
  private List<StreamLog.Event> emitted;
  private String ownerId;
  private String channelId;
  private String threadId;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(tempDir.resolve("checkpoints.db"));
    new SchemaManager(db).migrate();
    emitted = new ArrayList<>();
    streamLog = new StreamLog(db, (event, audience) -> emitted.add(event));
    var fdes = new FdeStore(db);
    ownerId = fdes.add("ada", "Ada", null, "admin").id();
    var channels = new ChannelStore(db, streamLog);
    channelId = channels.createChannel(ownerId, "c1", "app").value().id();
    var threads = new ThreadStore(db, streamLog);
    threadId =
        threads
            .createThread(
                ownerId,
                channelId,
                "t1",
                "Work",
                "Hello",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    emitted.clear();
  }

  @AfterEach
  void tearDown() {
    if (db != null) {
      db.close();
    }
  }

  @Test
  void autoPreTurnStoresHarnessAndCompanyAgentNamesWhileManualOmitsThem() {
    var now = Instant.parse("2026-12-26T10:00:00Z");
    var store = new CheckpointStore(db, () -> now);

    var manual =
        store.insert(
            threadId,
            "cp-20261226100000-0001",
            CheckpointStore.Kind.MANUAL,
            "Saved",
            "abc",
            null,
            ownerId);
    assertNull(manual.agent());
    assertNull(manual.agentName());
    assertFalse(manual.toMap().containsKey("agent"));
    assertFalse(manual.toMap().containsKey("agent_name"));

    var harnessAuto =
        store.insert(
            threadId,
            "cp-20261226100001-0002",
            CheckpointStore.Kind.AUTO_PRE_TURN,
            "",
            "abc",
            threadId + ".1",
            "claude-code",
            ownerId);
    assertEquals("claude-code", harnessAuto.agent());
    assertEquals("Claude Code", harnessAuto.agentName());
    assertEquals("claude-code", harnessAuto.toMap().get("agent"));
    assertEquals("Claude Code", harnessAuto.toMap().get("agent_name"));

    var routineId = "00000000-0000-7000-8000-000000000901";
    db.execute(
        """
        INSERT INTO routines (
            id, slug, name, channel_id, prompt, agent, trigger_kind, schedule_cron, thread_mode,
            approval_policy, enabled, created_by, created_at, updated_at)
        VALUES (?1, 'eng-lead', 'Eng Lead', ?2, 'Review PRs', 'claude-code', 'manual', NULL,
                'reuse_thread', 'ask_all', 1, ?3, ?4, ?4)""",
        routineId,
        channelId,
        ownerId,
        now);
    var companyAuto =
        store.insert(
            threadId,
            "cp-20261226100002-0003",
            CheckpointStore.Kind.AUTO_PRE_TURN,
            "",
            "abc",
            threadId + ".2",
            routineId,
            ownerId);
    assertEquals(routineId, companyAuto.agent());
    assertEquals("Eng Lead", companyAuto.agentName());

    var listed = store.list(threadId);
    assertEquals(3, listed.size());
    var foundCompany = store.find(threadId, companyAuto.id()).orElseThrow();
    assertEquals("Eng Lead", foundCompany.agentName());
    var foundHarness = store.find(threadId, harnessAuto.id()).orElseThrow();
    assertEquals("Claude Code", foundHarness.agentName());

    // Deleted routine omits agent_name rather than leaking a raw UUID into user-facing copy.
    db.execute("DELETE FROM routines WHERE id = ?1", routineId);
    var afterDelete = store.find(threadId, companyAuto.id()).orElseThrow();
    assertEquals(routineId, afterDelete.agent());
    assertNull(afterDelete.agentName());
    assertFalse(afterDelete.toMap().containsKey("agent_name"));
  }

  @Test
  void announceChangedAndComputerDeletionEmitPersonOnlyCheckpointsChanged() {
    var now = Instant.parse("2026-12-26T10:00:00Z");
    var store = new CheckpointStore(db, () -> now);

    CheckpointStore.announceChanged(streamLog, threadId, ownerId, now);
    assertEquals(1, emitted.size());
    var ev = emitted.getFirst();
    assertEquals(StreamLog.EventType.CHECKPOINTS_CHANGED, ev.type());
    assertEquals("", ev.channelId());
    assertEquals(ownerId, ev.personId());
    @SuppressWarnings("unchecked")
    var obj = (java.util.Map<String, Object>) YamlUtil.parseMap(ev.payload()).get("object");
    assertEquals(threadId, obj.get("thread_id"));

    // Deleting a computer with NO checkpoints emits computer.changed only (no checkpoints.changed).
    var computers = new ComputerStore(db, streamLog, () -> now);
    db.execute(
        "INSERT INTO channel_environments (channel_id, project) VALUES (?1, 'acme')", channelId);
    computers.begin(ownerId, threadId, List.of("t-00000001"), 10, true);
    computers.moved(threadId, ComputerStore.State.STARTING, ComputerStore.State.RUNNING);
    emitted.clear();
    assertTrue(computers.moved(threadId, ComputerStore.State.RUNNING, ComputerStore.State.GONE));
    assertTrue(
        emitted.stream().noneMatch(e -> e.type() == StreamLog.EventType.CHECKPOINTS_CHANGED),
        "no checkpoints.changed when 0 checkpoints existed");

    // Deleting a computer WITH checkpoints deletes them and emits person-only checkpoints.changed.
    computers.begin(ownerId, threadId, List.of("t-00000002"), 10, true);
    computers.moved(threadId, ComputerStore.State.STARTING, ComputerStore.State.RUNNING);
    store.insert(
        threadId,
        "cp-20261226100003-0004",
        CheckpointStore.Kind.MANUAL,
        "Keep",
        "abc",
        null,
        ownerId);
    emitted.clear();
    assertTrue(computers.moved(threadId, ComputerStore.State.RUNNING, ComputerStore.State.GONE));
    var cpEvents =
        emitted.stream().filter(e -> e.type() == StreamLog.EventType.CHECKPOINTS_CHANGED).toList();
    assertEquals(1, cpEvents.size());
    assertEquals(ownerId, cpEvents.getFirst().personId());
    assertEquals(Optional.empty(), store.find(threadId, "cp-20261226100003-0004"));
  }
}
