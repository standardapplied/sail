/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.time.temporal.ChronoUnit;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Durable SQLite-backed queue of agent wakes ({@code agent_wakes}) enforcing atomic burst
 * coalescing, single active running wake per agent, leased claims with crash recovery, and bounded
 * transient retry backoff (1m -> 5m -> 15m).
 */
public final class WakeStore {

  /** Default maximum attempts for a newly enqueued wake. */
  public static final int DEFAULT_MAX_ATTEMPTS = 3;

  /** Exponential-style backoff ladder for transient retryable failures: 1m, 5m, 15m. */
  public static final List<Duration> RETRY_BACKOFFS =
      List.of(Duration.ofMinutes(1), Duration.ofMinutes(5), Duration.ofMinutes(15));

  private static final String COLUMNS =
      "id, agent_id, thread_id, trigger_kind, coalesce_key, payload_json, status, attempt,"
          + " max_attempts, available_at, lease_until, lease_owner, last_error, created_at,"
          + " updated_at";

  static final String EXPIRED_LEASES_SQL =
      "SELECT id, agent_id, coalesce_key, attempt, max_attempts FROM agent_wakes"
          + " WHERE status = 'running' AND lease_until <= ?1";

  static final String LIST_BY_THREAD_SQL =
      "SELECT "
          + COLUMNS
          + " FROM agent_wakes WHERE thread_id = ?1 ORDER BY created_at ASC, id ASC";

  private static final String OWNER_ACTS_THREAD_SQL =
      "SELECT " + MessagingAccess.OWNER_ACTS + " FROM threads t WHERE t.id = ?1";

  static final String CLAIM_DUE_SQL =
      "SELECT "
          + COLUMNS
          + " FROM agent_wakes w"
          + " WHERE w.status = 'pending'"
          + "   AND w.available_at <= ?1"
          + "   AND NOT EXISTS ("
          + "       SELECT 1 FROM agent_wakes r"
          + "       WHERE r.agent_id = w.agent_id AND r.status = 'running')"
          + " ORDER BY w.available_at ASC, w.id ASC"
          + " LIMIT 1";

  /** Why a wake was enqueued. */
  public enum TriggerKind {
    SCHEDULE("schedule"),
    EVENT("event"),
    WEBHOOK("webhook"),
    MANUAL("manual"),
    CHILD_SETTLED("child_settled");

    private final String wire;

    TriggerKind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<TriggerKind> of(String wire) {
      for (var value : values()) {
        if (value.wire.equals(wire)) {
          return Optional.of(value);
        }
      }
      return Optional.empty();
    }
  }

  /** Lifecycle status of a durable wake row. */
  public enum WakeStatus {
    PENDING("pending"),
    RUNNING("running"),
    DONE("done"),
    SKIPPED_PRECHECK("skipped_precheck"),
    FAILED("failed"),
    DEAD_LETTER("dead_letter");

    private final String wire;

    WakeStatus(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<WakeStatus> of(String wire) {
      for (var value : values()) {
        if (value.wire.equals(wire)) {
          return Optional.of(value);
        }
      }
      return Optional.empty();
    }
  }

  /** Result state returned by {@link #markFailed}. */
  public enum FailureOutcome {
    RETRY_SCHEDULED,
    DEAD_LETTER,
    NOT_OWNED
  }

  /** Active/paused/archived state of a wake target's channel. */
  public enum ChannelState {
    ACTIVE,
    PAUSED,
    ARCHIVED,
    MISSING
  }

  /** Persisted wake row. */
  public record Wake(
      String id,
      String agentId,
      String threadId,
      TriggerKind triggerKind,
      String coalesceKey,
      String payloadJson,
      WakeStatus status,
      int attempt,
      int maxAttempts,
      Instant availableAt,
      Instant leaseUntil,
      String leaseOwner,
      String lastError,
      Instant createdAt,
      Instant updatedAt) {}

  /**
   * Outcome of {@link #enqueue}, indicating whether the request merged into an existing pending
   * row.
   */
  public record EnqueueResult(Wake wake, boolean coalesced) {}

  /** Outcome of {@link #markFailed}, with {@code nextAvailableAt} set when retrying. */
  public record FailResult(FailureOutcome outcome, Instant nextAvailableAt) {}

  private record ExpiredRow(
      String id, String agentId, String coalesceKey, int attempt, int maxAttempts) {}

  private record PeerRow(String id, Instant availableAt) {}

  private final Sqlite db;
  private final InstantSource clock;

  public WakeStore(Sqlite db, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Returns the retry backoff duration for 1-based {@code attempt} (1m -> 5m -> 15m). */
  public static Duration backoffForAttempt(int attempt) {
    var index = Math.max(0, Math.min(attempt - 1, RETRY_BACKOFFS.size() - 1));
    return RETRY_BACKOFFS.get(index);
  }

  /**
   * Enqueues a pending wake. When {@code coalesceKey} is non-blank and a pending wake already
   * exists for {@code (agentId, coalesceKey)}, updates its payload and {@code updated_at} while
   * keeping the earliest {@code available_at} and returns {@code coalesced = true}.
   */
  public EnqueueResult enqueue(
      String agentId,
      String threadId,
      TriggerKind triggerKind,
      String coalesceKey,
      String payloadJson,
      Instant availableAt,
      int maxAttempts) {
    var cleanAgent = Strings.requireNonBlank(agentId, "agentId").trim();
    var cleanThread = Strings.requireNonBlank(threadId, "threadId").trim();
    Objects.requireNonNull(triggerKind, "triggerKind");
    if (maxAttempts < 1) {
      throw new IllegalArgumentException("maxAttempts must be at least 1: " + maxAttempts);
    }
    var cleanKey = Strings.isBlank(coalesceKey) ? null : coalesceKey.trim();
    var cleanPayload = Strings.isBlank(payloadJson) ? "{}" : payloadJson;

    return db.transaction(
        () -> {
          var now = now();
          var effectiveAvailable =
              availableAt == null ? now : availableAt.truncatedTo(ChronoUnit.MILLIS);

          if (cleanKey != null) {
            var existing =
                db.queryOne(
                    "SELECT "
                        + COLUMNS
                        + " FROM agent_wakes"
                        + " WHERE agent_id = ?1 AND coalesce_key = ?2 AND status = 'pending'",
                    WakeStore::mapWake,
                    cleanAgent,
                    cleanKey);
            if (existing.isPresent()) {
              var current = existing.get();
              var inRetryBackoff = current.attempt() > 0 && current.availableAt().isAfter(now);
              var nextAvailable =
                  inRetryBackoff
                      ? current.availableAt()
                      : (effectiveAvailable.isBefore(current.availableAt())
                          ? effectiveAvailable
                          : current.availableAt());
              db.execute(
                  "UPDATE agent_wakes SET payload_json = ?2, available_at = ?3, updated_at = ?4"
                      + " WHERE id = ?1",
                  current.id(),
                  cleanPayload,
                  nextAvailable,
                  now);
              var updated =
                  new Wake(
                      current.id(),
                      current.agentId(),
                      current.threadId(),
                      current.triggerKind(),
                      current.coalesceKey(),
                      cleanPayload,
                      WakeStatus.PENDING,
                      current.attempt(),
                      current.maxAttempts(),
                      nextAvailable,
                      null,
                      null,
                      current.lastError(),
                      current.createdAt(),
                      now);
              return new EnqueueResult(updated, true);
            }
          }

          var id = Ids.newId().toString();
          db.execute(
              """
              INSERT INTO agent_wakes (
                  id, agent_id, thread_id, trigger_kind, coalesce_key, payload_json, status,
                  attempt, max_attempts, available_at, lease_until, lease_owner, last_error,
                  created_at, updated_at)
              VALUES (?1, ?2, ?3, ?4, ?5, ?6, 'pending', 0, ?7, ?8, NULL, NULL, NULL, ?9, ?9)""",
              id,
              cleanAgent,
              cleanThread,
              triggerKind.wire(),
              cleanKey,
              cleanPayload,
              maxAttempts,
              effectiveAvailable,
              now);
          var created =
              new Wake(
                  id,
                  cleanAgent,
                  cleanThread,
                  triggerKind,
                  cleanKey,
                  cleanPayload,
                  WakeStatus.PENDING,
                  0,
                  maxAttempts,
                  effectiveAvailable,
                  null,
                  null,
                  null,
                  now,
                  now);
          return new EnqueueResult(created, false);
        });
  }

  /**
   * Atomically recovers any expired running leases and claims the earliest due pending wake whose
   * {@code agent_id} currently has no running wake.
   */
  public Optional<Wake> claimNext(String leaseOwner, Duration leaseDuration) {
    var owner = Strings.requireNonBlank(leaseOwner, "leaseOwner").trim();
    requirePositive(leaseDuration, "leaseDuration");
    return db.transaction(
        () -> {
          var now = now();
          recoverExpiredLeasesInTx(now);
          var due = db.queryOne(CLAIM_DUE_SQL, WakeStore::mapWake, now);
          if (due.isEmpty()) {
            return Optional.empty();
          }
          var wake = due.get();
          var leaseUntil = now.plus(leaseDuration).truncatedTo(ChronoUnit.MILLIS);
          db.execute(
              "UPDATE agent_wakes"
                  + " SET status = 'running', attempt = attempt + 1, lease_owner = ?2,"
                  + "     lease_until = ?3, updated_at = ?4"
                  + " WHERE id = ?1 AND status = 'pending'",
              wake.id(),
              owner,
              leaseUntil,
              now);
          return Optional.of(
              new Wake(
                  wake.id(),
                  wake.agentId(),
                  wake.threadId(),
                  wake.triggerKind(),
                  wake.coalesceKey(),
                  wake.payloadJson(),
                  WakeStatus.RUNNING,
                  wake.attempt() + 1,
                  wake.maxAttempts(),
                  wake.availableAt(),
                  leaseUntil,
                  owner,
                  wake.lastError(),
                  wake.createdAt(),
                  now));
        });
  }

  /** Extends the lease of a running wake while still owned by {@code leaseOwner}. */
  public boolean renewLease(String wakeId, String leaseOwner, Duration leaseDuration) {
    var id = Strings.requireNonBlank(wakeId, "wakeId");
    var owner = Strings.requireNonBlank(leaseOwner, "leaseOwner").trim();
    requirePositive(leaseDuration, "leaseDuration");
    return db.transaction(
        () -> {
          var now = now();
          var leaseUntil = now.plus(leaseDuration).truncatedTo(ChronoUnit.MILLIS);
          db.execute(
              "UPDATE agent_wakes SET lease_until = ?3, updated_at = ?4"
                  + " WHERE id = ?1 AND status = 'running' AND lease_owner = ?2",
              id,
              owner,
              leaseUntil,
              now);
          return db.changes() > 0;
        });
  }

  /** Marks a running wake owned by {@code leaseOwner} as completed. */
  public boolean markDone(String wakeId, String leaseOwner) {
    var id = Strings.requireNonBlank(wakeId, "wakeId");
    var owner = Strings.requireNonBlank(leaseOwner, "leaseOwner").trim();
    return db.transaction(
        () -> {
          db.execute(
              "UPDATE agent_wakes"
                  + " SET status = 'done', lease_until = NULL, lease_owner = NULL,"
                  + "     last_error = NULL, updated_at = ?3"
                  + " WHERE id = ?1 AND status = 'running' AND lease_owner = ?2",
              id,
              owner,
              now());
          return db.changes() > 0;
        });
  }

  /** Marks a running wake owned by {@code leaseOwner} as skipped by zero-token precheck. */
  public boolean markSkippedPrecheck(String wakeId, String leaseOwner, String detail) {
    var id = Strings.requireNonBlank(wakeId, "wakeId");
    var owner = Strings.requireNonBlank(leaseOwner, "leaseOwner").trim();
    var note = Strings.isBlank(detail) ? null : detail.trim();
    return db.transaction(
        () -> {
          db.execute(
              "UPDATE agent_wakes"
                  + " SET status = 'skipped_precheck', lease_until = NULL, lease_owner = NULL,"
                  + "     last_error = ?3, updated_at = ?4"
                  + " WHERE id = ?1 AND status = 'running' AND lease_owner = ?2",
              id,
              owner,
              note,
              now());
          return db.changes() > 0;
        });
  }

  /**
   * Reschedules a running wake back to {@code pending} after {@code delay} without consuming an
   * attempt (for example when another turn is already open on its thread), handling coalesce
   * collisions cleanly.
   */
  public boolean reschedule(String wakeId, String leaseOwner, Duration delay, String reason) {
    var id = Strings.requireNonBlank(wakeId, "wakeId");
    var owner = Strings.requireNonBlank(leaseOwner, "leaseOwner").trim();
    requirePositive(delay, "delay");
    var note = Strings.isBlank(reason) ? null : reason.trim();
    return db.transaction(
        () -> {
          var currentOpt = findOwnedRunningInTx(id, owner);
          if (currentOpt.isEmpty()) {
            return false;
          }
          var current = currentOpt.get();
          var now = now();
          var nextAt = now.plus(delay).truncatedTo(ChronoUnit.MILLIS);
          if (hasPendingCoalescePeerInTx(current)) {
            db.execute(
                "UPDATE agent_wakes"
                    + " SET status = 'failed', lease_until = NULL, lease_owner = NULL,"
                    + "     last_error = ?2, updated_at = ?3"
                    + " WHERE id = ?1",
                id,
                note,
                now);
            return true;
          }
          db.execute(
              "UPDATE agent_wakes"
                  + " SET status = 'pending', attempt = MAX(0, attempt - 1), available_at = ?2,"
                  + "     lease_until = NULL, lease_owner = NULL, last_error = ?3, updated_at = ?4"
                  + " WHERE id = ?1",
              id,
              nextAt,
              note,
              now);
          return true;
        });
  }

  /**
   * Records a failure on a running wake owned by {@code leaseOwner}. Transient retryable failures
   * below {@code max_attempts} schedule a retry using the 1m -> 5m -> 15m ladder (folding cleanly
   * into any newer pending wake with the same {@code coalesce_key}); hard failures or exhausted
   * attempts transition to {@code dead_letter}.
   */
  public FailResult markFailed(
      String wakeId, String leaseOwner, String error, boolean transientRetryable) {
    var id = Strings.requireNonBlank(wakeId, "wakeId");
    var owner = Strings.requireNonBlank(leaseOwner, "leaseOwner").trim();
    var cleanError = Strings.isBlank(error) ? "Wake execution failed." : error.trim();
    return db.transaction(
        () -> {
          var currentOpt = findOwnedRunningInTx(id, owner);
          if (currentOpt.isEmpty()) {
            return new FailResult(FailureOutcome.NOT_OWNED, null);
          }
          var current = currentOpt.get();
          var now = now();
          if (!transientRetryable || current.attempt() >= current.maxAttempts()) {
            db.execute(
                "UPDATE agent_wakes"
                    + " SET status = 'dead_letter', lease_until = NULL, lease_owner = NULL,"
                    + "     last_error = ?2, updated_at = ?3"
                    + " WHERE id = ?1",
                id,
                cleanError,
                now);
            return new FailResult(FailureOutcome.DEAD_LETTER, null);
          }

          var retryAt =
              now.plus(backoffForAttempt(current.attempt())).truncatedTo(ChronoUnit.MILLIS);
          if (current.coalesceKey() != null) {
            var peer =
                db.queryOne(
                    "SELECT id, available_at FROM agent_wakes"
                        + " WHERE agent_id = ?1 AND coalesce_key = ?2 AND status = 'pending'",
                    row -> new PeerRow(row.text(0), row.instant(1)),
                    current.agentId(),
                    current.coalesceKey());
            if (peer.isPresent()) {
              var effectiveRetry =
                  retryAt.isAfter(peer.get().availableAt()) ? retryAt : peer.get().availableAt();
              db.execute(
                  "UPDATE agent_wakes SET available_at = ?2, updated_at = ?3 WHERE id = ?1",
                  peer.get().id(),
                  effectiveRetry,
                  now);
              db.execute(
                  "UPDATE agent_wakes"
                      + " SET status = 'failed', lease_until = NULL, lease_owner = NULL,"
                      + "     last_error = ?2, updated_at = ?3"
                      + " WHERE id = ?1",
                  id,
                  cleanError,
                  now);
              return new FailResult(FailureOutcome.RETRY_SCHEDULED, effectiveRetry);
            }
          }

          db.execute(
              "UPDATE agent_wakes"
                  + " SET status = 'pending', available_at = ?2, lease_until = NULL,"
                  + "     lease_owner = NULL, last_error = ?3, updated_at = ?4"
                  + " WHERE id = ?1",
              id,
              retryAt,
              cleanError,
              now);
          return new FailResult(FailureOutcome.RETRY_SCHEDULED, retryAt);
        });
  }

  /** Looks up one wake row by id. */
  public Optional<Wake> findById(String wakeId) {
    var id = Strings.requireNonBlank(wakeId, "wakeId");
    return db.read(
        () ->
            db.queryOne(
                "SELECT " + COLUMNS + " FROM agent_wakes WHERE id = ?1", WakeStore::mapWake, id));
  }

  /** Lists all wakes associated with {@code threadId}, oldest first. */
  public List<Wake> listByThread(String threadId) {
    var id = Strings.requireNonBlank(threadId, "threadId");
    return db.read(() -> db.query(LIST_BY_THREAD_SQL, WakeStore::mapWake, id));
  }

  /** Reads whether {@code channelId} is active, paused, archived, or missing. */
  public ChannelState channelState(String channelId) {
    if (Strings.isBlank(channelId)) {
      return ChannelState.MISSING;
    }
    return db.read(
        () ->
            db.queryOne(
                    "SELECT archived_at IS NOT NULL,"
                        + " (agents_paused != 0 OR (SELECT agents_paused FROM catalog) != 0)"
                        + " FROM channels WHERE id = ?1",
                    row -> {
                      if (row.integer(0) != 0) {
                        return ChannelState.ARCHIVED;
                      }
                      return row.integer(1) != 0 ? ChannelState.PAUSED : ChannelState.ACTIVE;
                    },
                    channelId)
                .orElse(ChannelState.MISSING));
  }

  /** Whether {@code threadId}'s owner currently acts in the thread ({@link MessagingAccess}). */
  public boolean ownerActsInThread(String threadId) {
    if (Strings.isBlank(threadId)) {
      return false;
    }
    return db.read(
        () ->
            db.queryOne(OWNER_ACTS_THREAD_SQL, row -> row.integer(0) != 0, threadId).orElse(false));
  }

  private void recoverExpiredLeasesInTx(Instant now) {
    var expired =
        db.query(
            EXPIRED_LEASES_SQL,
            row ->
                new ExpiredRow(
                    row.text(0),
                    row.text(1),
                    row.text(2),
                    (int) row.integer(3),
                    (int) row.integer(4)),
            now);
    for (var row : expired) {
      if (row.attempt() >= row.maxAttempts()) {
        db.execute(
            "UPDATE agent_wakes"
                + " SET status = 'dead_letter', lease_until = NULL, lease_owner = NULL,"
                + "     last_error = COALESCE(last_error, 'Lease expired after max attempts'),"
                + "     updated_at = ?2"
                + " WHERE id = ?1",
            row.id(),
            now);
      } else if (row.coalesceKey() != null
          && db.queryOne(
                  "SELECT 1 FROM agent_wakes"
                      + " WHERE agent_id = ?1 AND coalesce_key = ?2 AND status = 'pending'",
                  r -> 1,
                  row.agentId(),
                  row.coalesceKey())
              .isPresent()) {
        db.execute(
            "UPDATE agent_wakes"
                + " SET status = 'failed', lease_until = NULL, lease_owner = NULL,"
                + "     last_error = COALESCE(last_error, 'Lease expired with newer wake pending'),"
                + "     updated_at = ?2"
                + " WHERE id = ?1",
            row.id(),
            now);
      } else {
        db.execute(
            "UPDATE agent_wakes"
                + " SET status = 'pending', lease_until = NULL, lease_owner = NULL, updated_at = ?2"
                + " WHERE id = ?1",
            row.id(),
            now);
      }
    }
  }

  private Optional<Wake> findOwnedRunningInTx(String id, String owner) {
    return db.queryOne(
        "SELECT "
            + COLUMNS
            + " FROM agent_wakes"
            + " WHERE id = ?1 AND status = 'running' AND lease_owner = ?2",
        WakeStore::mapWake,
        id,
        owner);
  }

  private boolean hasPendingCoalescePeerInTx(Wake wake) {
    if (wake.coalesceKey() == null) {
      return false;
    }
    return db.queryOne(
            "SELECT 1 FROM agent_wakes"
                + " WHERE agent_id = ?1 AND coalesce_key = ?2 AND status = 'pending'",
            row -> 1,
            wake.agentId(),
            wake.coalesceKey())
        .isPresent();
  }

  private Instant now() {
    return clock.instant().truncatedTo(ChronoUnit.MILLIS);
  }

  private static void requirePositive(Duration duration, String field) {
    Objects.requireNonNull(duration, field);
    if (duration.isZero() || duration.isNegative()) {
      throw new IllegalArgumentException(field + " must be positive: " + duration);
    }
  }

  private static Wake mapWake(Sqlite.Row row) {
    return new Wake(
        row.text(0),
        row.text(1),
        row.text(2),
        TriggerKind.of(row.text(3)).orElseThrow(),
        row.text(4),
        row.text(5),
        WakeStatus.of(row.text(6)).orElseThrow(),
        (int) row.integer(7),
        (int) row.integer(8),
        row.instant(9),
        row.isNull(10) ? null : row.instant(10),
        row.text(11),
        row.text(12),
        row.instant(13),
        row.instant(14));
  }
}
