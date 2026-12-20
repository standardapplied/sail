/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneOffset;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * UTC-day API spend rollups over {@code routine_runs} using {@code idx_routine_runs_started} with
 * zero full scans or temporary sorts (K4b).
 */
public final class DailySpend {

  private static final String API_BILLING_FILTER =
      " AND (billing_source IS NULL OR billing_source != 'subscription')";

  private DailySpend() {}

  /** Start of the UTC calendar day containing {@code now}. */
  public static Instant utcDayStart(Instant now) {
    return LocalDate.ofInstant(now, ZoneOffset.UTC).atStartOfDay(ZoneOffset.UTC).toInstant();
  }

  /** Company-wide routine API spend in cents for the UTC calendar day containing {@code now}. */
  public static long companyDailySpentCents(Sqlite db, Instant now) {
    return db.queryOne(
            "SELECT COALESCE(SUM(cost_cents), 0) FROM routine_runs"
                + " WHERE started_at >= ?1"
                + API_BILLING_FILTER,
            row -> row.integer(0),
            utcDayStart(now))
        .orElse(0L);
  }

  /**
   * Per-routine API spend in cents for the UTC calendar day containing {@code now}, computed in one
   * range-indexed query over {@code idx_routine_runs_started} (routines with {@code 0} spend are
   * omitted).
   */
  public static Map<String, Long> dailySpentByRoutineInTx(Sqlite db, Instant now) {
    var out = new LinkedHashMap<String, Long>();
    db.query(
        "SELECT routine_id, cost_cents FROM routine_runs"
            + " WHERE started_at >= ?1 AND cost_cents > 0"
            + API_BILLING_FILTER,
        row -> {
          out.merge(row.text(0), row.integer(1), Long::sum);
          return Boolean.TRUE;
        },
        utcDayStart(now));
    return Map.copyOf(out);
  }
}
