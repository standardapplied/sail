/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RoutineRun;
import ai.singlr.sail.routine.RoutineTypes.RoutineTrigger;
import ai.singlr.sail.routine.RoutineTypes.RunPage;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.store.DailySpend;
import ai.singlr.sail.store.MessagingAccess;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.PageToken;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.RoutineDeskThread;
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

  /** Latest run summary on a routine list row (N3). */
  public record LastRun(String status, Instant at) {}

  /** Routine paired with its triggers, UTC-day API spend, and latest run (K4a, K4b, N3). */
  public record Summary(
      Routine routine,
      List<RoutineTrigger> triggers,
      long dailySpentCents,
      LastRun lastRun,
      Instant effectiveNextRunAt) {

    public Summary(Routine routine, List<RoutineTrigger> triggers, long dailySpentCents) {
      this(routine, triggers, dailySpentCents, null, routine.nextRunAt());
    }
  }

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
          return new Positioned<>(summarizeInTx(db, list, now), position);
        });
  }

  /**
   * Lists routines anchored to home channel {@code channelId} (verifying active membership) with
   * inline {@code triggers}, UTC-day {@code daily_spent_cents}, and latest run in one snapshot.
   */
  public static Positioned<List<Summary>> listForChannel(
      Sqlite db, String personId, String channelId, Instant now) {
    Objects.requireNonNull(db, "db");
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    Objects.requireNonNull(now, "now");
    return db.read(
        () -> {
          new MessagingAccess(db).checkChannelMember(personId, channelId);
          var position = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT "
                      + RoutineSupport.ROUTINE_COLS
                      + " FROM routines r"
                      + " WHERE r.channel_id = ?1"
                      + " ORDER BY r.name ASC, r.id ASC",
                  RoutineSupport::mapRoutine,
                  channelId);
          if (list.isEmpty()) {
            return new Positioned<>(List.of(), position);
          }
          return new Positioned<>(summarizeInTx(db, list, now), position);
        });
  }

  private static List<Summary> summarizeInTx(Sqlite db, List<Routine> list, Instant now) {
    var ids = list.stream().map(Routine::id).toList();
    var triggersByRoutine = listTriggersByRoutineIdsInTx(db, ids);
    var spentByRoutine = DailySpend.dailySpentByRoutineInTx(db, now);
    var latestRunByRoutine = latestRunsByRoutineIdsInTx(db, ids);
    return list.stream()
        .map(
            r -> {
              var triggers = triggersByRoutine.getOrDefault(r.id(), List.of());
              return new Summary(
                  r,
                  triggers,
                  spentByRoutine.getOrDefault(r.id(), 0L),
                  latestRunByRoutine.get(r.id()),
                  effectiveNextRunAt(r, triggers));
            })
        .toList();
  }

  /**
   * Reads one visible routine (by id or slug) with inline {@code triggers}, UTC-day {@code
   * daily_spent_cents}, latest run, and effective {@code next_run_at} in one read snapshot (S7).
   */
  public static Positioned<Summary> findForPerson(
      Sqlite db, String personId, String idOrSlug, Instant now) {
    Objects.requireNonNull(db, "db");
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Routine id");
    Objects.requireNonNull(now, "now");
    return db.read(
        () -> {
          var position = StreamLog.position(db);
          var routine =
              RoutineSupport.findVisibleInTx(db, personId, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          var ids = List.of(routine.id());
          var triggers =
              listTriggersByRoutineIdsInTx(db, ids).getOrDefault(routine.id(), List.of());
          var spent = DailySpend.dailySpentByRoutineInTx(db, now).getOrDefault(routine.id(), 0L);
          var lastRun = latestRunsByRoutineIdsInTx(db, ids).get(routine.id());
          return new Positioned<>(
              new Summary(routine, triggers, spent, lastRun, effectiveNextRunAt(routine, triggers)),
              position);
        });
  }

  /**
   * Lists one keyset-paged slice of runs of a routine visible to {@code personId} alongside the
   * stream cursor of the same read snapshot (S3, S4), ordered by {@code (started_at DESC, id DESC)}
   * using {@code idx_routine_runs_routine}.
   */
  public static Positioned<RunPage> listRunsPageForPerson(
      Sqlite db, String personId, String idOrSlug, String beforeToken, int limit) {
    Objects.requireNonNull(db, "db");
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Routine id");
    var bounded = Math.max(1, Math.min(limit, RoutineSupport.MAX_RUNS_LIMIT));
    var cursor =
        beforeToken == null
            ? null
            : PageToken.decodePosition(PageToken.Scope.ROUTINE_RUNS, beforeToken);
    return db.read(
        () -> {
          var position = StreamLog.position(db);
          var routine =
              RoutineSupport.findVisibleInTx(db, personId, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          List<RoutineRun> rows;
          if (cursor == null) {
            rows =
                db.query(
                    "SELECT "
                        + RoutineStore.RUN_COLS
                        + " FROM routine_runs WHERE routine_id = ?1"
                        + " ORDER BY started_at DESC, id DESC LIMIT ?2",
                    RoutineSupport::mapRun,
                    routine.id(),
                    bounded + 1);
          } else {
            rows =
                db.query(
                    "SELECT "
                        + RoutineStore.RUN_COLS
                        + " FROM routine_runs WHERE routine_id = ?1"
                        + "   AND (started_at < ?2 OR (started_at = ?2 AND id < ?3))"
                        + " ORDER BY started_at DESC, id DESC LIMIT ?4",
                    RoutineSupport::mapRun,
                    routine.id(),
                    cursor.millis(),
                    cursor.id(),
                    bounded + 1);
          }
          var hasMore = rows.size() > bounded;
          var page = hasMore ? rows.subList(0, bounded) : rows;
          Optional<String> next = Optional.empty();
          if (hasMore) {
            var last = page.getLast();
            next =
                Optional.of(
                    PageToken.encodePosition(
                        PageToken.Scope.ROUTINE_RUNS,
                        new PageToken.Position(0L, last.startedAt().toEpochMilli(), last.id())));
          }
          return new Positioned<>(new RunPage(page, next), position);
        });
  }

  /**
   * Resolves the effective routine {@link RoutineTypes.ApprovalPolicy} governing {@code threadId}:
   * an active routine run's policy takes precedence; otherwise an enabled routine that owns {@code
   * threadId} as its desk thread ({@code routines.thread_id}) or created it for a non-mention
   * {@code new_thread} run in the same channel ({@code routine_runs.thread_id}) supplies its
   * policy so interactive follow-up turns inherit the routine's configured approvals without
   * leaking policy into disabled/moved desk threads or ordinary human threads that merely {@code
   * @mentioned} a company agent.
   */
  public static Optional<RoutineTypes.ApprovalPolicy> approvalPolicyForThread(
      Sqlite db, String threadId) {
    Objects.requireNonNull(db, "db");
    if (Strings.isBlank(threadId)) {
      return Optional.empty();
    }
    return db.read(
        () -> {
          var active = activeRunForThreadInTx(db, threadId);
          if (active.isPresent()) {
            return Optional.of(active.get().approvalPolicy());
          }
          record DeskPolicy(boolean enabled, RoutineTypes.ApprovalPolicy policy) {}
          var desk =
              db.queryOne(
                  """
                  SELECT enabled, approval_policy
                  FROM routines
                  WHERE thread_id = ?1
                  ORDER BY created_at ASC, id ASC
                  LIMIT 1""",
                  row ->
                      new DeskPolicy(
                          row.integer(0) != 0,
                          RoutineTypes.ApprovalPolicy.of(row.text(1))
                              .orElse(RoutineTypes.ApprovalPolicy.ASK_OUTBOUND)),
                  threadId);
          if (desk.isPresent()) {
            return desk.get().enabled() ? Optional.of(desk.get().policy()) : Optional.empty();
          }
          return db.queryOne(
              """
              SELECT r.approval_policy
              FROM routine_runs rr
              JOIN routines r ON r.id = rr.routine_id
              JOIN threads t ON t.id = rr.thread_id
              WHERE rr.thread_id = ?1
                AND rr.trigger_source NOT LIKE 'mention:%'
                AND r.enabled != 0
                AND r.thread_mode = 'new_thread'
                AND r.channel_id = t.channel_id
              ORDER BY rr.started_at DESC
              LIMIT 1""",
              row ->
                  RoutineTypes.ApprovalPolicy.of(row.text(0))
                      .orElse(RoutineTypes.ApprovalPolicy.ASK_OUTBOUND),
              threadId);
        });
  }

  static Optional<RoutineTypes.ActiveRun> activeRunForThreadInTx(Sqlite db, String threadId) {
    return db.queryOne(
        """
        SELECT rr.id, rr.routine_id, r.budget_cents, r.approval_policy, rr.cost_cents,
               rr.trigger_source
        FROM routine_runs rr
        JOIN routines r ON r.id = rr.routine_id
        WHERE rr.thread_id = ?1
          AND rr.status IN ('queued', 'running', 'waiting_approval')
        ORDER BY rr.started_at DESC
        LIMIT 1""",
        row ->
            new RoutineTypes.ActiveRun(
                row.text(0),
                row.text(1),
                row.integer(2),
                RoutineTypes.ApprovalPolicy.of(row.text(3))
                    .orElse(RoutineTypes.ApprovalPolicy.ASK_OUTBOUND),
                row.integer(4),
                row.text(5)),
        threadId);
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
        () -> {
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
              billingSource);
          RoutineDeskThread.announceRunUpdateInTx(routines.db, routineId, endedAt);
        });
  }

  private static Instant effectiveNextRunAt(Routine routine, List<RoutineTrigger> triggers) {
    if (!routine.enabled()) {
      return null;
    }
    var earliest = routine.nextRunAt();
    for (var trigger : triggers) {
      if (!trigger.enabled() || trigger.nextRunAt() == null) {
        continue;
      }
      if (earliest == null || trigger.nextRunAt().isBefore(earliest)) {
        earliest = trigger.nextRunAt();
      }
    }
    return earliest;
  }

  private static Map<String, LastRun> latestRunsByRoutineIdsInTx(
      Sqlite db, List<String> routineIds) {
    var result = new LinkedHashMap<String, LastRun>();
    for (var start = 0; start < routineIds.size(); start += TRIGGER_BATCH_SIZE) {
      var chunk =
          routineIds.subList(start, Math.min(start + TRIGGER_BATCH_SIZE, routineIds.size()));
      var values = new StringBuilder();
      for (var i = 0; i < chunk.size(); i++) {
        if (i > 0) {
          values.append(", ");
        }
        values.append("(?").append(i + 1).append(')');
      }
      var sql =
          "WITH targets(routine_id) AS (VALUES "
              + values
              + ") SELECT t.routine_id,"
              + " (SELECT json_object('status', rr.status, 'at', COALESCE(rr.ended_at, rr.started_at))"
              + "  FROM routine_runs rr"
              + "  WHERE rr.routine_id = t.routine_id"
              + "  ORDER BY rr.started_at DESC, rr.id DESC LIMIT 1)"
              + " FROM targets t";
      db.query(
          sql,
          row -> {
            var json = row.text(1);
            if (json != null && !json.isBlank()) {
              var parsed = YamlUtil.parseJsonLine(json, MessagingLimits.DETAIL_MAX);
              var status = parsed.get("status") instanceof String s && !s.isBlank() ? s : null;
              var at =
                  parsed.get("at") instanceof Number n ? Instant.ofEpochMilli(n.longValue()) : null;
              if (status != null && at != null) {
                result.put(row.text(0), new LastRun(status, at));
              }
            }
            return Boolean.TRUE;
          },
          chunk.toArray(new Object[0]));
    }
    return Map.copyOf(result);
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
