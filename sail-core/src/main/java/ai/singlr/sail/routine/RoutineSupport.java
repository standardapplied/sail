/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RoutineRun;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Sqlite;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.time.DateTimeException;
import java.time.Instant;
import java.time.ZoneId;

/** Validation and SQLite row mapping helpers for {@link RoutineStore}. */
final class RoutineSupport {

  static final int MAX_PROMPT_CHARS = 32_000;
  static final int MAX_NAME_CHARS = 128;
  static final int MAX_DESCRIPTION_CHARS = 1024;
  static final int MAX_RUNS_LIMIT = 200;

  private RoutineSupport() {}

  static String requireSlug(String slug) {
    StageSkill.requireName(slug);
    return slug;
  }

  static String requireBoundedText(String raw, String field, int maxChars) {
    var trimmed = Strings.requireNonBlank(raw, field).trim();
    if (trimmed.length() > maxChars) {
      throw new IllegalArgumentException(field + " must be at most " + maxChars + " characters.");
    }
    return trimmed;
  }

  static String boundedOptional(String raw, String field, int maxChars) {
    if (raw == null) {
      return "";
    }
    var trimmed = raw.trim();
    if (trimmed.length() > maxChars) {
      throw new IllegalArgumentException(field + " must be at most " + maxChars + " characters.");
    }
    return trimmed;
  }

  static ZoneId validateZone(String raw) {
    var name = Strings.isBlank(raw) ? "UTC" : raw.trim();
    try {
      return ZoneId.of(name);
    } catch (DateTimeException e) {
      throw new IllegalArgumentException("Invalid timezone '" + name + "'.", e);
    }
  }

  static String validateCron(TriggerKind kind, String rawCron, ZoneId zone) {
    if (kind != TriggerKind.SCHEDULE) {
      return Strings.isBlank(rawCron) ? null : CronSchedule.parse(rawCron, zone).expression();
    }
    if (Strings.isBlank(rawCron)) {
      throw new IllegalArgumentException("schedule_cron is required for scheduled routines.");
    }
    return CronSchedule.parse(rawCron, zone).expression();
  }

  static Instant computeNextRun(
      boolean enabled, TriggerKind kind, String cron, ZoneId zone, Instant now) {
    if (!enabled || kind != TriggerKind.SCHEDULE || cron == null) {
      return null;
    }
    return CronSchedule.parse(cron, zone).nextAfter(now);
  }

  static void requireBudget(long budgetCents) {
    if (budgetCents < 0) {
      throw new IllegalArgumentException("budget_cents must be non-negative.");
    }
  }

  static void requireOwnerOrAdmin(String actorId, String ownerId, boolean isAdmin) {
    if (!isAdmin && !actorId.equals(ownerId)) {
      throw new MessagingRefusedException(
          "Only the routine owner or an admin may manage this routine.");
    }
  }

  static void requireOwnerAssignment(String actorId, String ownerId, boolean isAdmin) {
    if (!isAdmin && !actorId.equals(ownerId)) {
      throw new MessagingRefusedException("Only an admin may assign a routine to another owner.");
    }
  }

  static ThreadMode defaultThreadMode(ThreadMode mode) {
    return mode != null ? mode : ThreadMode.NEW_THREAD;
  }

  static ApprovalPolicy defaultApproval(ApprovalPolicy policy) {
    return policy != null ? policy : ApprovalPolicy.ASK_OUTBOUND;
  }

  static String mintWebhookSecret(TriggerKind kind) {
    return kind == TriggerKind.WEBHOOK ? Secrets.mint("whsec") : null;
  }

  static String hashSecret(String rawSecret) {
    return rawSecret != null ? Secrets.hash(rawSecret) : null;
  }

  static boolean secretMatches(String storedHash, String providedSecret) {
    var actualHash = Secrets.hash(providedSecret);
    return MessageDigest.isEqual(
        storedHash.getBytes(StandardCharsets.UTF_8), actualHash.getBytes(StandardCharsets.UTF_8));
  }

  static Routine mapRoutine(Sqlite.Row row) {
    return new Routine(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        row.integer(4) != 0,
        TriggerKind.of(row.text(5)).orElseThrow(),
        row.text(6),
        row.text(7),
        !row.isNull(8),
        row.text(9),
        row.text(10),
        row.text(11),
        row.text(12),
        ThreadMode.of(row.text(13)).orElseThrow(),
        row.text(14),
        row.integer(15),
        ApprovalPolicy.of(row.text(16)).orElseThrow(),
        row.isNull(17) ? null : row.instant(17),
        row.isNull(18) ? null : row.instant(18),
        row.text(19),
        row.instant(20),
        row.instant(21));
  }

  static RoutineRun mapRun(Sqlite.Row row) {
    return new RoutineRun(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        RunStatus.of(row.text(4)).orElseThrow(),
        row.integer(5),
        row.text(6),
        row.text(7),
        row.instant(8),
        row.isNull(9) ? null : row.instant(9));
  }
}
