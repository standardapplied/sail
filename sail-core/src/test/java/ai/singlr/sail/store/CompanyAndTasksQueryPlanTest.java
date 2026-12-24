/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Objects;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** Verifies indexed SQLite query plans and batch chunking for I9, I10, and I11 reads. */
class CompanyAndTasksQueryPlanTest {

  private Sqlite db;
  private Clock savedClock;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-12-15T12:00:00Z"), ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void passkeyCountsTasksPeopleBatchAndCompanyAgentsUseIndexedPlansWithZeroTempBTree() {
    var passkeyPlan = explain(FdeStore.PASSKEY_COUNTS_SQL);
    assertTrue(
        passkeyPlan.contains("USING COVERING INDEX idx_webauthn_credentials_fde"),
        "expected covering index scan on webauthn_credentials: " + passkeyPlan);
    assertFalse(passkeyPlan.contains("TEMP B-TREE"), passkeyPlan);

    var tasksPeopleSql =
        "SELECT id, COALESCE(NULLIF(TRIM(display_name), ''), handle) FROM fdes WHERE id IN (?, ?, ?)";
    var tasksPeoplePlan = explain(tasksPeopleSql, "fde_1", "fde_2", "fde_3");
    assertTrue(
        tasksPeoplePlan.contains("SEARCH fdes USING INDEX sqlite_autoindex_fdes_1"),
        "expected PK index lookup on fdes: " + tasksPeoplePlan);
    assertFalse(tasksPeoplePlan.contains("SCAN fdes"), tasksPeoplePlan);
    assertFalse(tasksPeoplePlan.contains("TEMP B-TREE"), tasksPeoplePlan);

    var companyAgentsPlan = explain(ChannelAgents.VISIBLE_CHANNEL_PROJECTS_SQL, "fde_1");
    assertTrue(
        companyAgentsPlan.contains("SEARCH m USING INDEX idx_channel_members_member"),
        "expected member index lookup on channel_members: " + companyAgentsPlan);
    assertFalse(companyAgentsPlan.contains("SCAN "), companyAgentsPlan);
    assertFalse(companyAgentsPlan.contains("TEMP B-TREE"), companyAgentsPlan);

    var routinesPlan = explain(VisibleCompanyAgents.VISIBLE_DETAILS_SQL, "fde_1");
    assertTrue(
        routinesPlan.contains("SEARCH m USING INDEX idx_channel_members_member"),
        "expected member index lookup on channel_members: " + routinesPlan);
    assertTrue(
        routinesPlan.contains("SEARCH r USING INDEX idx_routines_channel"),
        "expected channel index lookup on routines: " + routinesPlan);
    assertTrue(
        routinesPlan.contains("SEARCH rr USING INDEX idx_routine_runs_active"),
        "expected active-run index lookup on routine_runs: " + routinesPlan);
    assertFalse(routinesPlan.contains("SCAN "), routinesPlan);

    var queuedCandidatesPlan = explain(ThreadQueue.queuedCandidatesSql(2), "t1", 0L, "t2", 0L);
    assertTrue(
        queuedCandidatesPlan.contains("SEARCH m USING PRIMARY KEY (thread_id=? AND seq>?)"),
        "expected per-thread primary-key range seek on messages: " + queuedCandidatesPlan);
    assertFalse(queuedCandidatesPlan.contains("SCAN m "), queuedCandidatesPlan);
    assertFalse(queuedCandidatesPlan.contains("SCAN t "), queuedCandidatesPlan);
    assertFalse(queuedCandidatesPlan.contains("SCAN cm "), queuedCandidatesPlan);
  }

  @Test
  void resolvePeopleChunksBatchesOverFiveHundredAndSortsDeterministicallyById() {
    var ids = new ArrayList<String>();
    db.transaction(
        () -> {
          for (int i = 0; i < 650; i++) {
            var id = String.format("fde_%032d", 650 - i);
            ids.add(id);
            db.execute(
                "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
                    + " VALUES (?, ?, ?, NULL, 'member', 'active', 1)",
                id,
                "user" + i,
                i % 5 == 0 ? "   " : "User " + i);
          }
        });
    ids.add("fde_missing");
    var beforeStatements = db.statements();
    var resolved = TaskBoard.resolvePeople(db, ids);
    assertEquals(2L, db.statements() - beforeStatements, "651 ids chunked at 500 = 2 queries");
    assertEquals(650, resolved.size());

    var sortedIds = new ArrayList<>(ids.subList(0, 650));
    Collections.sort(sortedIds);
    assertEquals(sortedIds, resolved.stream().map(TaskBoard.PersonName::id).toList());
    // Blank display_name falls back to handle.
    assertEquals("user0", resolved.getLast().name());
  }

  @Test
  void latestArtifactsAndRoutineLastRunPlansUseIndexedSeeksWithoutScans() {
    var artifactsPlan =
        explain(
            "WITH targets(thread_id) AS (VALUES (?2), (?3))"
                + " SELECT t.thread_id,"
                + " (SELECT COALESCE(NULLIF(a.filename, ''), a.title)"
                + "  FROM artifacts a"
                + "  WHERE a.thread_id = t.thread_id"
                + "    AND (a.scope = 'thread'"
                + "         OR (a.scope = 'person' AND a.owner_id = ?1)"
                + "         OR (a.scope = 'channel' AND EXISTS ("
                + "             SELECT 1 FROM channel_members cm"
                + "             WHERE cm.channel_id = a.channel_id AND cm.member_id = ?1"
                + "               AND cm.left_at IS NULL))"
                + "         OR a.scope = 'company')"
                + "  ORDER BY a.updated_at DESC, a.id DESC LIMIT 1)"
                + " FROM targets t",
            "fde_ada",
            "00000000-0000-7000-8000-000000000001",
            "00000000-0000-7000-8000-000000000002");
    assertTrue(artifactsPlan.contains("idx_artifacts_thread"), artifactsPlan);
    assertFalse(artifactsPlan.contains("SCAN a"), artifactsPlan);
    assertFalse(artifactsPlan.contains("USE TEMP B-TREE"), artifactsPlan);

    var runsPlan =
        explain(
            "WITH targets(routine_id) AS (VALUES (?1), (?2))"
                + " SELECT t.routine_id,"
                + " (SELECT json_object('status', rr.status, 'at', COALESCE(rr.ended_at, rr.started_at))"
                + "  FROM routine_runs rr"
                + "  WHERE rr.routine_id = t.routine_id"
                + "  ORDER BY rr.started_at DESC, rr.id DESC LIMIT 1)"
                + " FROM targets t",
            "00000000-0000-7000-8000-000000000001",
            "00000000-0000-7000-8000-000000000002");
    assertTrue(runsPlan.contains("idx_routine_runs_routine"), runsPlan);
    assertFalse(runsPlan.contains("SCAN rr"), runsPlan);
    assertFalse(runsPlan.contains("USE TEMP B-TREE"), runsPlan);

    var routineRefPlan =
        explain(MessagingAccess.THREAD_SHARED_SQL, "00000000-0000-7000-8000-000000000001");
    assertTrue(routineRefPlan.contains("idx_routines_thread"), routineRefPlan);
    assertTrue(routineRefPlan.contains("idx_routine_triggers_routine"), routineRefPlan);
    assertTrue(routineRefPlan.contains("idx_routine_runs_routine"), routineRefPlan);
    assertFalse(routineRefPlan.contains("SCAN routine_runs"), routineRefPlan);
    assertFalse(routineRefPlan.contains("SCAN q"), routineRefPlan);
    assertFalse(routineRefPlan.contains("SCAN l"), routineRefPlan);
    assertFalse(routineRefPlan.contains("USE TEMP B-TREE"), routineRefPlan);

    var openTurnsPlan =
        explain(
            VisibleCompanyAgents.OPEN_TURNS_IN_CHANNEL_SQL,
            "00000000-0000-7000-8000-000000000001",
            "fde_ada");
    assertTrue(openTurnsPlan.contains("idx_thread_turns_open"), openTurnsPlan);
    assertTrue(openTurnsPlan.contains("idx_routines_thread"), openTurnsPlan);
    assertFalse(openTurnsPlan.contains("SCAN thread_turns"), openTurnsPlan);
    assertFalse(openTurnsPlan.contains("USE TEMP B-TREE"), openTurnsPlan);

    var inboxThreadPlan =
        explain(ThreadRename.ACTIVE_INBOX_FOR_THREAD_SQL, "00000000-0000-7000-8000-000000000001");
    assertTrue(inboxThreadPlan.contains("idx_inbox_items_thread"), inboxThreadPlan);
    assertFalse(inboxThreadPlan.contains("SCAN inbox_items"), inboxThreadPlan);
    assertFalse(inboxThreadPlan.contains("USE TEMP B-TREE"), inboxThreadPlan);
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
