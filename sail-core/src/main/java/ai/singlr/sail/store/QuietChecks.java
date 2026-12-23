/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;

/**
 * Quiet-check folding helpers for proactive routines (O1): counts {@code noop} and {@code
 * skipped_precheck} runs between the previous loud run and a new wake, and stamps {@code
 * routine_runs.woke_at} when a {@code routine_woke} divider note lands.
 */
public final class QuietChecks {

  /** Count and earliest timestamp of quiet runs folded before a loud wake (O1). */
  public record Summary(int count, Instant since) {}

  private static final String RUN_STARTED_SQL =
      "SELECT started_at FROM routine_runs WHERE id = ?1 AND routine_id = ?2";

  private static final String PREV_LOUD_RUN_SQL =
      """
      SELECT started_at, id
      FROM routine_runs
      WHERE routine_id = ?1
        AND id <> ?2
        AND (status IN ('completed', 'failed', 'budget_exceeded') OR woke_at IS NOT NULL)
        AND started_at <= ?3
        AND (started_at < ?3 OR id < ?2)
      ORDER BY started_at DESC, id DESC
      LIMIT 1""";

  private static final String QUIET_BETWEEN_SQL =
      """
      SELECT COUNT(*), MIN(COALESCE(ended_at, started_at))
      FROM routine_runs
      WHERE routine_id = ?1
        AND status IN ('noop', 'skipped_precheck')
        AND started_at >= ?2 AND started_at <= ?4
        AND (started_at > ?2 OR id > ?3)
        AND (started_at < ?4 OR id < ?5)""";

  private static final String QUIET_BEFORE_ONLY_SQL =
      """
      SELECT COUNT(*), MIN(COALESCE(ended_at, started_at))
      FROM routine_runs
      WHERE routine_id = ?1
        AND status IN ('noop', 'skipped_precheck')
        AND started_at <= ?2
        AND (started_at < ?2 OR id < ?3)""";

  private static final String MARK_RUN_WOKE_SQL =
      "UPDATE routine_runs SET woke_at = ?2 WHERE id = ?1 AND woke_at IS NULL";

  private static final String IS_DESK_THREAD_SQL =
      "SELECT 1 FROM routines WHERE id = ?1 AND thread_id = ?2";

  private QuietChecks() {}

  /**
   * Counts quiet runs ({@code noop}, {@code skipped_precheck}) for {@code routineId} between the
   * previous loud run and {@code runId}, returning {@code null} when none occurred or when {@code
   * runId} is absent from {@code routine_runs}.
   */
  static Summary beforeRunInTx(Sqlite db, String routineId, String runId) {
    var startedAt =
        db.queryOne(RUN_STARTED_SQL, row -> row.instant(0), runId, routineId).orElse(null);
    if (startedAt == null) {
      return null;
    }
    record LoudMarker(Instant startedAt, String id) {}
    var prevLoud =
        db.queryOne(
                PREV_LOUD_RUN_SQL,
                row -> new LoudMarker(row.instant(0), row.text(1)),
                routineId,
                runId,
                startedAt)
            .orElse(null);
    var summary =
        prevLoud == null
            ? db.queryOne(
                QUIET_BEFORE_ONLY_SQL, QuietChecks::mapSummary, routineId, startedAt, runId)
            : db.queryOne(
                QUIET_BETWEEN_SQL,
                QuietChecks::mapSummary,
                routineId,
                prevLoud.startedAt(),
                prevLoud.id(),
                startedAt,
                runId);
    return summary.filter(s -> s.count() > 0 && s.since() != null).orElse(null);
  }

  /**
   * Marks {@code runId} as having woken loud and announces a desk update if quiet checks folded.
   */
  static void markWokeInTx(
      Sqlite db, String routineId, String runId, String threadId, Instant at, boolean hadQuiet) {
    db.execute(MARK_RUN_WOKE_SQL, runId, at);
    if (hadQuiet
        && db.queryOne(IS_DESK_THREAD_SQL, row -> row.integer(0), routineId, threadId)
            .isPresent()) {
      RoutineDeskThread.announceChangedInTx(db, threadId, at);
    }
  }

  private static Summary mapSummary(Sqlite.Row row) {
    var count = (int) row.integer(0);
    return new Summary(count, row.isNull(1) ? null : row.instant(1));
  }
}
