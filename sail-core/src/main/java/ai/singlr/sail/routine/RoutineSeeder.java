/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.Objects;

/**
 * Seeds the default {@code Chief of Staff} routine exactly once per company using {@code
 * company_seeds('chief_of_staff')}, so deleting it later never causes it to reappear.
 */
public final class RoutineSeeder {

  public static final String SEED_KEY = "chief_of_staff";
  public static final String SLUG = "chief-of-staff";
  public static final String NAME = "Chief of Staff";
  public static final String CRON = "0 8 * * 1-5";
  public static final String TIMEZONE = "UTC";
  public static final long BUDGET_CENTS = 500L;
  public static final ApprovalPolicy APPROVAL_POLICY = ApprovalPolicy.ASK_OUTBOUND;

  private static final String DEFAULT_AGENT = "claude-code";
  private static final String DESCRIPTION =
      "Weekday morning operational briefing covering open tasks, pending approvals, and active"
          + " threads.";
  private static final String PROMPT =
      "Review open tasks, pending approvals, and recent channel activity. Post a concise morning"
          + " briefing highlighting blockers, priorities, and recommended next steps.";

  private RoutineSeeder() {}

  /**
   * Seeds the default Chief of Staff routine for {@code channelId} and {@code ownerId} if {@value
   * #SEED_KEY} has never been recorded. Returns {@code true} only when the seed was inserted.
   */
  public static boolean seedIfAbsent(
      Sqlite db, String channelId, String ownerId, String agent, Instant now) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(channelId, "channelId");
    Objects.requireNonNull(ownerId, "ownerId");
    Objects.requireNonNull(now, "now");
    var trimmed = agent == null ? "" : agent.trim();
    var effectiveAgent = Harnesses.names().contains(trimmed) ? trimmed : DEFAULT_AGENT;
    var nextRun = CronSchedule.parse(CRON, ZoneOffset.UTC).nextAfter(now);
    return db.transaction(
        () -> {
          var alreadySeeded =
              db.queryOne("SELECT 1 FROM company_seeds WHERE seed_key = ?1", row -> 1, SEED_KEY)
                  .isPresent();
          if (alreadySeeded) {
            return false;
          }
          db.execute(
              "INSERT INTO company_seeds (seed_key, seeded_at) VALUES (?1, ?2)", SEED_KEY, now);
          var slugExists =
              db.queryOne("SELECT 1 FROM routines WHERE slug = ?1", row -> 1, SLUG).isPresent();
          if (slugExists) {
            return false;
          }
          var routineId = Ids.newId().toString();
          db.execute(
              """
              INSERT INTO routines (
                  id, slug, name, description, enabled, trigger_kind, schedule_cron, timezone,
                  webhook_secret_hash, channel_id, owner_id, agent, prompt, thread_mode,
                  thread_id, budget_cents, approval_policy, next_run_at, last_run_at,
                  created_by, updated_by, created_at, updated_at)
              VALUES (?1, ?2, ?3, ?4, 1, ?5, ?6, ?7, NULL, ?8, ?9, ?10, ?11, ?12, NULL,
                      ?13, ?14, ?15, NULL, ?9, ?9, ?16, ?16)""",
              routineId,
              SLUG,
              NAME,
              DESCRIPTION,
              TriggerKind.SCHEDULE.wire(),
              CRON,
              TIMEZONE,
              channelId,
              ownerId,
              effectiveAgent,
              PROMPT,
              ThreadMode.NEW_THREAD.wire(),
              BUDGET_CENTS,
              APPROVAL_POLICY.wire(),
              nextRun,
              now);
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(channelId), "routine", routineId, now);
          return true;
        });
  }

  /**
   * Attempts to seed the Chief of Staff routine on the oldest existing channel that has an active
   * member, if not already seeded. Returns {@code true} when seeded.
   */
  public static boolean seedForDefaultChannel(Sqlite db, Instant now) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(now, "now");
    var alreadySeeded =
        db.read(
            () ->
                db.queryOne("SELECT 1 FROM company_seeds WHERE seed_key = ?1", row -> 1, SEED_KEY)
                    .isPresent());
    if (alreadySeeded) {
      return false;
    }
    record Target(String channelId, String ownerId, String agent) {}
    var target =
        db.read(
            () ->
                db.queryOne(
                    """
                    SELECT c.id, m.member_id, COALESCE(c.default_agent, ?1)
                    FROM channels c
                    JOIN channel_members m
                      ON m.channel_id = c.id AND m.left_at IS NULL AND m.kind = 'person'
                    JOIN fdes f ON f.id = m.member_id AND f.status = 'active'
                    ORDER BY c.created_at ASC, m.joined_at ASC
                    LIMIT 1""",
                    row -> new Target(row.text(0), row.text(1), row.text(2)),
                    DEFAULT_AGENT));
    return target
        .map(t -> seedIfAbsent(db, t.channelId(), t.ownerId(), t.agent(), now))
        .orElse(false);
  }
}
