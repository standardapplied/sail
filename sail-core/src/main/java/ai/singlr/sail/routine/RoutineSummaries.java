/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RoutineTrigger;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.store.DailySpend;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Batched read projections for {@code GET /v1/routines} (inline {@code triggers} and UTC-day {@code
 * daily_spent_cents} in one snapshot with zero N+1 queries; K4a, K4b) and daily budget evaluation.
 */
public final class RoutineSummaries {

  private static final int TRIGGER_BATCH_SIZE = 200;

  /** Routine paired with its attached multi-triggers and UTC-day API spend (K4a, K4b). */
  public record Summary(Routine routine, List<RoutineTrigger> triggers, long dailySpentCents) {}

  private RoutineSummaries() {}

  /**
   * Lists visible routines with inline {@code triggers} and UTC-day {@code daily_spent_cents} in
   * one consistent read snapshot with zero N+1 queries (K4a, K4b).
   */
  public static Positioned<List<Summary>> listForPerson(Sqlite db, String personId, Instant now) {
    Objects.requireNonNull(db, "db");
    MessagingLimits.requirePersonId(personId, "Person id");
    Objects.requireNonNull(now, "now");
    return db.read(
        () -> {
          var position = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT "
                      + RoutineSupport.ROUTINE_COLS
                      + " FROM routines r"
                      + " JOIN channel_members m"
                      + "   ON m.channel_id = r.channel_id AND m.member_id = ?1 AND m.left_at IS NULL"
                      + " ORDER BY r.name ASC, r.id ASC",
                  RoutineSupport::mapRoutine,
                  personId);
          if (list.isEmpty()) {
            return new Positioned<>(List.of(), position);
          }
          var ids = list.stream().map(Routine::id).toList();
          var triggersByRoutine = listTriggersByRoutineIdsInTx(db, ids);
          var spentByRoutine = DailySpend.dailySpentByRoutineInTx(db, now);
          var summaries =
              list.stream()
                  .map(
                      r ->
                          new Summary(
                              r,
                              triggersByRoutine.getOrDefault(r.id(), List.of()),
                              spentByRoutine.getOrDefault(r.id(), 0L)))
                  .toList();
          return new Positioned<>(summaries, position);
        });
  }

  /**
   * Returns a human-readable refusal when {@code routine}'s or the company's UTC-day API budget
   * ceiling has been reached as of {@code now}.
   */
  public static Optional<String> checkDailyBudgetExceeded(Sqlite db, Routine routine, Instant now) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(routine, "routine");
    Objects.requireNonNull(now, "now");
    return db.read(() -> RoutineSupport.checkDailyBudgetExceeded(db, routine, now));
  }

  /**
   * Records a terminal {@code routine_runs} ledger row for a Company Agent thread {@code @mention}
   * turn (K4e), so API spend updates {@code daily_spent_cents}, trips {@code daily_budget_cents},
   * and appears in {@code GET /v1/routines/{id}/runs} while subscription spend stays {@code 0}.
   */
  public static void recordMentionRun(
      RoutineStore routines,
      String routineId,
      String threadId,
      RunStatus status,
      long costCents,
      String billingSource,
      String summary,
      String error,
      Instant startedAt,
      Instant endedAt) {
    Objects.requireNonNull(routines, "routines");
    Objects.requireNonNull(routineId, "routineId");
    Objects.requireNonNull(threadId, "threadId");
    Objects.requireNonNull(status, "status");
    Objects.requireNonNull(startedAt, "startedAt");
    Objects.requireNonNull(endedAt, "endedAt");
    var effectiveCost = "subscription".equals(billingSource) ? 0L : Math.max(0L, costCents);
    var runId = Ids.newId().toString();
    routines.db.transaction(
        () ->
            routines.db.execute(
                """
                INSERT INTO routine_runs (
                    id, routine_id, trigger_source, thread_id, status, cost_cents, summary, error,
                    started_at, ended_at, billing_source)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)""",
                runId,
                routineId,
                "mention:" + threadId,
                threadId,
                status.wire(),
                effectiveCost,
                summary,
                error,
                startedAt,
                endedAt,
                billingSource));
  }

  private static Map<String, List<RoutineTrigger>> listTriggersByRoutineIdsInTx(
      Sqlite db, List<String> routineIds) {
    var grouped = new LinkedHashMap<String, List<RoutineTrigger>>();
    for (var start = 0; start < routineIds.size(); start += TRIGGER_BATCH_SIZE) {
      var chunk =
          routineIds.subList(start, Math.min(start + TRIGGER_BATCH_SIZE, routineIds.size()));
      var placeholders = new StringBuilder();
      var params = new Object[chunk.size()];
      for (var i = 0; i < chunk.size(); i++) {
        if (i > 0) {
          placeholders.append(", ");
        }
        placeholders.append('?').append(i + 1);
        params[i] = chunk.get(i);
      }
      var rows =
          db.query(
              "SELECT "
                  + RoutineTriggerStore.TRIGGER_COLS
                  + " FROM routine_triggers t"
                  + " WHERE t.routine_id IN ("
                  + placeholders
                  + ") ORDER BY t.routine_id ASC, t.created_at ASC, t.id ASC",
              RoutineTriggerStore::mapTrigger,
              params);
      for (var trigger : rows) {
        grouped.computeIfAbsent(trigger.routineId(), ignored -> new ArrayList<>()).add(trigger);
      }
    }
    var immutable = new LinkedHashMap<String, List<RoutineTrigger>>(grouped.size());
    grouped.forEach((id, list) -> immutable.put(id, List.copyOf(list)));
    return Map.copyOf(immutable);
  }
}
