/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.time.ZonedDateTime;
import java.time.temporal.ChronoUnit;
import java.util.BitSet;
import java.util.Objects;

/**
 * Standard 5-field cron schedule ({@code minute hour dom month dow}) supporting {@code *}, {@code
 * *&#47;n}, {@code a-b}, {@code a-b/n}, and comma-separated lists. Both {@code 0} and {@code 7}
 * represent Sunday in {@code dow}.
 */
public final class CronSchedule {

  private static final int MAX_SEARCH_YEARS = 8;
  private static final int[] MAX_DAYS_IN_MONTH = {
    0, 31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31
  };

  private final String expression;
  private final ZoneId defaultZone;
  private final BitSet minutes;
  private final BitSet hours;
  private final BitSet daysOfMonth;
  private final BitSet months;
  private final BitSet daysOfWeek;
  private final boolean domWildcard;
  private final boolean dowWildcard;

  private CronSchedule(
      String expression,
      ZoneId defaultZone,
      BitSet minutes,
      BitSet hours,
      BitSet daysOfMonth,
      BitSet months,
      BitSet daysOfWeek,
      boolean domWildcard,
      boolean dowWildcard) {
    this.expression = expression;
    this.defaultZone = defaultZone;
    this.minutes = minutes;
    this.hours = hours;
    this.daysOfMonth = daysOfMonth;
    this.months = months;
    this.daysOfWeek = daysOfWeek;
    this.domWildcard = domWildcard;
    this.dowWildcard = dowWildcard;
  }

  /** Parses a 5-field cron expression using UTC as the default zone. */
  public static CronSchedule parse(String expression) {
    return parse(expression, ZoneOffset.UTC);
  }

  /** Parses a 5-field cron expression bound to {@code zone}. */
  public static CronSchedule parse(String expression, ZoneId zone) {
    Objects.requireNonNull(zone, "zone");
    if (expression == null || expression.isBlank()) {
      throw new IllegalArgumentException("Cron expression is required.");
    }
    var trimmed = expression.trim();
    var parts = trimmed.split("\\s+");
    if (parts.length != 5) {
      throw new IllegalArgumentException(
          "Cron expression must have exactly 5 fields (minute hour dom month dow): '"
              + trimmed
              + "'.");
    }
    var minutes = CronField.parse(parts[0], 0, 59, false, "minute");
    var hours = CronField.parse(parts[1], 0, 23, false, "hour");
    var dom = CronField.parse(parts[2], 1, 31, false, "day-of-month");
    var months = CronField.parse(parts[3], 1, 12, false, "month");
    var dow = CronField.parse(parts[4], 0, 7, true, "day-of-week");
    var domWild = isWildcard(parts[2]);
    var dowWild = isWildcard(parts[4]);
    var schedule =
        new CronSchedule(trimmed, zone, minutes, hours, dom, months, dow, domWild, dowWild);
    if (!schedule.hasAnyCalendarDate()) {
      throw new IllegalArgumentException(
          "Cron expression '" + trimmed + "' matches no valid calendar date.");
    }
    return schedule;
  }

  /** Returns the canonical expression string. */
  public String expression() {
    return expression;
  }

  /** Computes the next matching instant strictly after {@code from} in this schedule's zone. */
  public Instant nextAfter(Instant from) {
    return nextAfter(from, defaultZone);
  }

  /**
   * Computes the next matching instant strictly after {@code from} in {@code zone}, advancing on
   * wall-clock {@link LocalDateTime} so DST fall-back hours fire at most once and non-existent
   * spring-forward gap times are skipped.
   */
  public Instant nextAfter(Instant from, ZoneId zone) {
    Objects.requireNonNull(from, "from");
    Objects.requireNonNull(zone, "zone");
    var rules = zone.getRules();
    var candidate =
        from.atZone(zone).toLocalDateTime().truncatedTo(ChronoUnit.MINUTES).plusMinutes(1);
    var limit = candidate.plusYears(MAX_SEARCH_YEARS);
    while (candidate.isBefore(limit)) {
      if (!months.get(candidate.getMonthValue())) {
        candidate = candidate.plusMonths(1).withDayOfMonth(1).withHour(0).withMinute(0);
        continue;
      }
      if (!matchesDay(candidate)) {
        candidate = candidate.plusDays(1).withHour(0).withMinute(0);
        continue;
      }
      if (!hours.get(candidate.getHour())) {
        candidate = candidate.plusHours(1).withMinute(0);
        continue;
      }
      if (!minutes.get(candidate.getMinute())) {
        candidate = candidate.plusMinutes(1);
        continue;
      }
      if (rules.getValidOffsets(candidate).isEmpty()) {
        var transition = rules.getTransition(candidate);
        candidate =
            transition != null
                ? transition.getDateTimeAfter()
                : candidate.plusHours(1).withMinute(0);
        continue;
      }
      var result = ZonedDateTime.of(candidate, zone).toInstant();
      if (result.isAfter(from)) {
        return result;
      }
      candidate = candidate.plusMinutes(1);
    }
    throw new IllegalArgumentException(
        "Cron expression '"
            + expression
            + "' produces no date within "
            + MAX_SEARCH_YEARS
            + " years.");
  }

  private boolean matchesDay(LocalDateTime dt) {
    var domMatch = daysOfMonth.get(dt.getDayOfMonth());
    var dow = dt.getDayOfWeek().getValue() % 7;
    var dowMatch = daysOfWeek.get(dow);
    return (!domWildcard && !dowWildcard) ? (domMatch || dowMatch) : (domMatch && dowMatch);
  }

  private boolean hasAnyCalendarDate() {
    if (!dowWildcard) {
      return true;
    }
    for (var month = 1; month <= 12; month++) {
      if (!months.get(month)) {
        continue;
      }
      for (var day = 1; day <= MAX_DAYS_IN_MONTH[month]; day++) {
        if (daysOfMonth.get(day)) {
          return true;
        }
      }
    }
    return false;
  }

  private static boolean isWildcard(String token) {
    return "*".equals(token) || "*/1".equals(token);
  }
}
