/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.identity.ActingAs;
import ai.singlr.sail.identity.Actor;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Pattern;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Every stored instant is an integer millisecond: each instant column of every table is declared
 * {@code INTEGER}, every row written through a store, a trigger or a default holds one, and order
 * and expiry compare those integers.
 */
@ActingAs(value = Actor.Lane.CLI, handle = "uday")
class InstantsStoredAsMillisTest {

  private static final Pattern INSTANT_COLUMN = Pattern.compile(".*_at|timestamp|stale_since");
  private static final Instant PINNED = Instant.parse("2026-10-20T19:09:51.123456789Z");

  private Sqlite db;
  private Clock clock;

  @BeforeEach
  void setUp() {
    clock = DateTimeUtils.clock;
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "proj");
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = clock;
    db.close();
  }

  private record Column(String table, String name) {}

  private List<Column> instantColumns() {
    var columns = new ArrayList<Column>();
    for (var table :
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
            row -> row.text(0))) {
      for (var column :
          db.query("SELECT name FROM pragma_table_info(?)", row -> row.text(0), table)) {
        if (INSTANT_COLUMN.matcher(column).matches()) {
          columns.add(new Column(table, column));
        }
      }
    }
    return columns;
  }

  @Test
  void everyInstantColumnOfEveryTableIsDeclaredAnInteger() {
    var columns = instantColumns();

    assertTrue(columns.size() > 20, columns.toString());
    for (var column : columns) {
      assertEquals(
          "INTEGER",
          db.queryOne(
                  "SELECT type FROM pragma_table_info(?) WHERE name = ?",
                  row -> row.text(0),
                  column.table(),
                  column.name())
              .orElseThrow(),
          column.toString());
    }
  }

  @Test
  void whatTheStoresTriggersAndDefaultsWriteIsAnIntegerMillisecondOfTheClock() {
    DateTimeUtils.clock = Clock.fixed(PINNED, ZoneOffset.UTC);
    var uday = new FdeStore(db).add("uday", "Uday", "uday@x.dev", "admin").id();
    new TokenStore(db).create("ci", "member", null, Duration.ofHours(1));
    var log = new StreamLog(db, (e, a) -> {});
    var channels = new ChannelStore(db, log);
    var channel = channels.createChannel(uday, "c-1", "general").value();
    var threads = new ThreadStore(db, log);
    threads.createThread(
        uday, channel.id(), "t-1", "First", "hi", ThreadStore.Visibility.CHANNEL, List.of());

    var texts = new ArrayList<String>();
    for (var column : instantColumns()) {
      texts.addAll(
          db.query(
              "SELECT '%s.%s' FROM %s WHERE typeof(%s) NOT IN ('integer', 'null')"
                  .formatted(column.table(), column.name(), column.table(), column.name()),
              row -> row.text(0)));
    }
    assertEquals(List.of(), texts, "no instant is stored as text");
    var millis = PINNED.toEpochMilli();
    assertEquals(
        millis,
        db.queryOne(
                "SELECT created_at FROM channels WHERE id = ?", row -> row.integer(0), channel.id())
            .orElseThrow());
  }

  @Test
  void aClockFinerThanAMillisecondIsReadBackAtTheMillisecondItWasStoredAt() {
    DateTimeUtils.clock = Clock.fixed(PINNED, ZoneOffset.UTC);
    var uday = new FdeStore(db).add("uday", "Uday", "uday@x.dev", "admin").id();
    var channels = new ChannelStore(db, new StreamLog(db, (e, a) -> {}));

    var created = channels.createChannel(uday, "c-fine", "fine").value();

    var stored =
        db.queryOne(
                "SELECT created_at FROM channels WHERE id = ?", row -> row.instant(0), created.id())
            .orElseThrow();
    assertEquals(Instant.parse("2026-10-20T19:09:51.123Z"), stored);
    assertEquals("2026-10-20T19:09:51.123Z", DateTimeUtils.format(stored));
  }

  @Test
  void anExpiryOneMillisecondPastIsSweptAndOneMillisecondAheadIsKeptInEveryTable() {
    var now = Instant.parse("2026-10-20T19:09:39.656Z");
    DateTimeUtils.clock = Clock.fixed(now, ZoneOffset.UTC);
    var fde = new FdeStore(db);
    fde.add("ada", "Ada", "ada@x.dev", "member");
    var id = fde.byHandle("ada").orElseThrow().id();
    for (var sign : List.of("past", "ahead")) {
      var expiry = sign.equals("past") ? now.minusMillis(1) : now.plusMillis(1);
      db.execute(
          "INSERT INTO sessions (token_hash, fde_id, created_at, expires_at) VALUES (?, ?, ?, ?)",
          sign,
          id,
          now,
          expiry);
      db.execute(
          "INSERT INTO webauthn_challenges (id, challenge, ceremony, fde_id, created_at,"
              + " expires_at) VALUES (?, 'c', 'assert', ?, ?, ?)",
          sign,
          id,
          now,
          expiry);
      db.execute(
          "INSERT INTO enrollment_tickets (token_hash, fde_id, created_at, expires_at)"
              + " VALUES (?, ?, ?, ?)",
          sign,
          id,
          now,
          expiry);
      db.execute(
          "INSERT INTO api_tokens (token_hash, name, role, created_at, expires_at)"
              + " VALUES (?, ?, 'member', ?, ?)",
          sign,
          sign,
          now,
          expiry);
    }

    assertEquals(4, ExpiredRowSweeper.sweep(db));

    for (var table :
        List.of("sessions", "webauthn_challenges", "enrollment_tickets", "api_tokens")) {
      assertEquals(
          List.of(now.plusMillis(1)),
          db.query("SELECT expires_at FROM " + table, row -> row.instant(0)),
          table);
    }
  }

  @Test
  void instantsAcrossASecondBoundaryOrderAsTime() {
    var uday = new FdeStore(db).add("uday", "Uday", "uday@x.dev", "admin").id();
    var channels = new ChannelStore(db, new StreamLog(db, (e, a) -> {}));
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-10-20T19:09:51.999Z"), ZoneOffset.UTC);
    var first = channels.createChannel(uday, "c-1", "zz-first").value();
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-10-20T19:09:52.000Z"), ZoneOffset.UTC);
    var second = channels.createChannel(uday, "c-2", "aa-second").value();

    assertEquals(
        List.of(first.id(), second.id()),
        db.query("SELECT id FROM channels ORDER BY created_at", row -> row.text(0)));
  }
}
