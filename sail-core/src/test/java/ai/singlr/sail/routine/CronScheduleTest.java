/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.time.ZonedDateTime;
import org.junit.jupiter.api.Test;

class CronScheduleTest {

  @Test
  void weekdaysAtEightAmUtcSkipWeekend() {
    var cron = CronSchedule.parse("0 8 * * 1-5", ZoneOffset.UTC);
    var fridayMorning = Instant.parse("2026-06-05T08:00:00Z");
    assertEquals(Instant.parse("2026-06-08T08:00:00Z"), cron.nextAfter(fridayMorning));

    var mondayBefore = Instant.parse("2026-06-08T07:59:30Z");
    assertEquals(Instant.parse("2026-06-08T08:00:00Z"), cron.nextAfter(mondayBefore));
  }

  @Test
  void supportsStepRangesListsAndSundayAsZeroOrSeven() {
    var everyFifteen = CronSchedule.parse("*/15 * * * *");
    assertEquals(
        Instant.parse("2026-06-01T10:15:00Z"),
        everyFifteen.nextAfter(Instant.parse("2026-06-01T10:01:00Z")));

    var sundayZero = CronSchedule.parse("30 9 * * 0");
    var sundaySeven = CronSchedule.parse("30 9 * * 7");
    var saturday = Instant.parse("2026-06-06T12:00:00Z");
    assertEquals(Instant.parse("2026-06-07T09:30:00Z"), sundayZero.nextAfter(saturday));
    assertEquals(Instant.parse("2026-06-07T09:30:00Z"), sundaySeven.nextAfter(saturday));

    var everyOtherFromSundaySeven = CronSchedule.parse("0 9 * * 7/2");
    assertEquals(
        Instant.parse("2026-06-07T09:00:00Z"), everyOtherFromSundaySeven.nextAfter(saturday));
    assertEquals(
        Instant.parse("2026-06-09T09:00:00Z"),
        everyOtherFromSundaySeven.nextAfter(Instant.parse("2026-06-07T09:00:00Z")));

    var listed = CronSchedule.parse("5,25,45 10-12/2 1,15 * *");
    assertEquals(
        Instant.parse("2026-06-01T10:05:00Z"),
        listed.nextAfter(Instant.parse("2026-06-01T09:59:00Z")));
    assertEquals(
        Instant.parse("2026-06-01T12:05:00Z"),
        listed.nextAfter(Instant.parse("2026-06-01T10:45:00Z")));
  }

  @Test
  void respectsTimezoneAndDstSpringForwardAndFallBack() {
    var ny = ZoneId.of("America/New_York");
    var cron = CronSchedule.parse("0 9 * * *", ny);
    var winter = Instant.parse("2026-01-15T13:00:00Z");
    assertEquals(Instant.parse("2026-01-15T14:00:00Z"), cron.nextAfter(winter));
    var summer = Instant.parse("2026-07-15T12:00:00Z");
    assertEquals(Instant.parse("2026-07-15T13:00:00Z"), cron.nextAfter(summer));

    var springCron = CronSchedule.parse("30 2 * * *", ny);
    var beforeSpringGap = ZonedDateTime.parse("2026-03-08T01:00:00-05:00[America/New_York]");
    var afterSpringGap = springCron.nextAfter(beforeSpringGap.toInstant());
    assertEquals(
        ZonedDateTime.parse("2026-03-09T02:30:00-04:00[America/New_York]").toInstant(),
        afterSpringGap,
        "non-existent 02:30 spring-forward gap is skipped");

    var fallCron = CronSchedule.parse("30 1 * * *", ny);
    var beforeFallOverlap = ZonedDateTime.parse("2026-11-01T00:59:00-04:00[America/New_York]");
    var firstFire = fallCron.nextAfter(beforeFallOverlap.toInstant());
    assertEquals(
        ZonedDateTime.parse("2026-11-01T01:30:00-04:00[America/New_York]").toInstant(), firstFire);
    var secondFire = fallCron.nextAfter(firstFire);
    assertEquals(
        ZonedDateTime.parse("2026-11-02T01:30:00-05:00[America/New_York]").toInstant(),
        secondFire,
        "fall-back repeated hour fires at most once per day");

    var duringSecondHour = ZonedDateTime.parse("2026-11-01T01:15:00-05:00[America/New_York]");
    assertEquals(
        ZonedDateTime.parse("2026-11-02T01:30:00-05:00[America/New_York]").toInstant(),
        fallCron.nextAfter(duringSecondHour.toInstant()),
        "already-fired wall-clock minute during second overlap hour advances to next day");
  }

  @Test
  void domAndDowSemanticsWildcardStepOneAndCenturyLeapDay() {
    var domOrDow = CronSchedule.parse("0 0 15 * 1");
    assertEquals(
        Instant.parse("2026-06-08T00:00:00Z"),
        domOrDow.nextAfter(Instant.parse("2026-06-07T00:00:00Z")));

    var domStepOneWithDow = CronSchedule.parse("0 8 */1 * 1");
    assertEquals(
        Instant.parse("2026-06-08T08:00:00Z"),
        domStepOneWithDow.nextAfter(Instant.parse("2026-06-06T08:00:00Z")),
        "*/1 on dom behaves as wildcard so dow filter applies");

    var leap = CronSchedule.parse("0 0 29 2 *");
    assertEquals(
        Instant.parse("2028-02-29T00:00:00Z"),
        leap.nextAfter(Instant.parse("2026-03-01T00:00:00Z")));
    assertEquals(
        Instant.parse("2104-02-29T00:00:00Z"),
        leap.nextAfter(Instant.parse("2096-03-01T00:00:00Z")),
        "handles 8-year leap-day span across non-leap century year 2100");
  }

  @Test
  void rejectsInvalidCronSyntaxAndImpossibleDatesAtParseTime() {
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse(null));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("   "));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("* * * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("* * * * * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("60 * * * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("* 24 * * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("* * 0 * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("* * * 13 *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("* * * * 8"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("*/0 * * * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("10-5 * * * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("1,,2 * * * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("1/2/3 * * * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("1-2-3 * * * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("abc * * * *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("0 0 31 2 *"));
    assertThrows(IllegalArgumentException.class, () -> CronSchedule.parse("0 0 31 4 *"));
  }
}
