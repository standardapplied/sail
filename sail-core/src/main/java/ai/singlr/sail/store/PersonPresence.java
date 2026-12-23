/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.time.temporal.ChronoUnit;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Coarse, in-memory throttled presence recorder for authenticated human sessions (O5). Truncates
 * timestamps to whole minutes and persists {@code fdes.last_active_at} at most once per {@link
 * #TOUCH_INTERVAL} per person, emitting no stream events and avoiding write amplification on hot
 * API paths.
 */
public final class PersonPresence {

  /** Minimum interval between persisted coarse presence updates on {@code fdes.last_active_at}. */
  public static final Duration TOUCH_INTERVAL = Duration.ofMinutes(5);

  private static final String TOUCH_SQL =
      "UPDATE fdes SET last_active_at = ?2"
          + " WHERE id = ?1 AND status = 'active'"
          + "   AND (last_active_at IS NULL OR last_active_at <= ?3)";

  private final Sqlite db;
  private final InstantSource clock;
  private final ConcurrentHashMap<String, Instant> lastTouched = new ConcurrentHashMap<>();

  public PersonPresence(Sqlite db) {
    this(db, DateTimeUtils::now);
  }

  public PersonPresence(Sqlite db, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /**
   * Records coarse activity for {@code fdeId} if at least {@link #TOUCH_INTERVAL} has elapsed since
   * the previous touch.
   */
  public boolean touch(String fdeId) {
    if (Strings.isBlank(fdeId)) {
      return false;
    }
    var minute = clock.instant().truncatedTo(ChronoUnit.MINUTES);
    var previous = lastTouched.get(fdeId);
    if (previous != null
        && !minute.isBefore(previous)
        && minute.isBefore(previous.plus(TOUCH_INTERVAL))) {
      return false;
    }
    var cutoff = minute.minus(TOUCH_INTERVAL);
    var updated =
        db.transaction(
            () -> {
              db.execute(TOUCH_SQL, fdeId, minute, cutoff);
              return db.changes() > 0;
            });
    lastTouched.put(fdeId, minute);
    return updated;
  }
}
