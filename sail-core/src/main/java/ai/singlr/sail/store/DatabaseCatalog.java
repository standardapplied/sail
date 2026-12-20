/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Arrays;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Which database this is, and on a node which of main's databases it syncs with. The id is random,
 * minted when the database is created, kept by every upgrade and by every copy of the file: main's
 * database is the org, so main set up again from a copy of it is the same main to every node, and
 * main set up empty is another org. A node records main's catalog the first time a main that names
 * one welcomes it, and never replaces it.
 */
public final class DatabaseCatalog {

  /** Maximum length of the company/box display name. */
  public static final int NAME_MAX = 64;

  /** Maximum raw byte size of the company logo PNG (256 KiB). */
  public static final int LOGO_MAX_BYTES = 256 * 1024;

  /** Minimum width/height in pixels of the square company logo PNG. */
  public static final int LOGO_MIN_PX = 32;

  /** Maximum width/height in pixels of the square company logo PNG. */
  public static final int LOGO_MAX_PX = 1024;

  /** Refusal wording when uploaded logo bytes are not a valid square PNG within bounds. */
  public static final String INVALID_LOGO =
      "Company logo must be a square PNG image (32 to 1024 px, at most 256 KiB).";

  private static final byte[] PNG_SIGNATURE = {
    (byte) 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A
  };
  private static final int IHDR_TYPE = 0x49484452;
  private static final int IEND_TYPE = 0x49454E44;
  private static final int IHDR_DATA_LENGTH = 13;
  private static final int MIN_PNG_LENGTH = 33;
  private static final int ETAG_HEX_LENGTH = 16;

  /** Stored company logo PNG bytes paired with its 16-char lowercase hex SHA-256 ETag. */
  public record Logo(byte[] bytes, String etag) {}

  /**
   * Server identity, optional display name, optional logo ETag, and company privacy/RL/budget
   * defaults read atomically.
   */
  public record Metadata(
      String id,
      String name,
      String logoEtag,
      boolean cloakDefault,
      boolean rlOptIn,
      long dailyBudgetCents,
      boolean agentsPaused) {

    public Metadata(String id, String name, String logoEtag) {
      this(id, name, logoEtag, false, false, 0L, false);
    }

    public Metadata(
        String id, String name, String logoEtag, boolean cloakDefault, boolean rlOptIn) {
      this(id, name, logoEtag, cloakDefault, rlOptIn, 0L, false);
    }

    public Metadata(
        String id,
        String name,
        String logoEtag,
        boolean cloakDefault,
        boolean rlOptIn,
        long dailyBudgetCents) {
      this(id, name, logoEtag, cloakDefault, rlOptIn, dailyBudgetCents, false);
    }
  }

  private final Sqlite db;

  public DatabaseCatalog(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  /** This database's own catalog id. */
  public String id() {
    return db.queryOne("SELECT id FROM catalog", row -> row.text(0)).orElseThrow();
  }

  /**
   * Atomically reads this server's id, optional display name, optional logo ETag, and company
   * privacy/RL defaults.
   */
  public Metadata metadata() {
    return db.queryOne(
            "SELECT id, COALESCE(name, ''), COALESCE(logo_etag, ''), cloak_default, rl_opt_in,"
                + " daily_budget_cents, agents_paused FROM catalog",
            row ->
                new Metadata(
                    row.text(0),
                    row.text(1).isBlank() ? null : row.text(1),
                    row.text(2).isEmpty() ? null : row.text(2),
                    row.integer(3) != 0,
                    row.integer(4) != 0,
                    row.integer(5),
                    row.integer(6) != 0))
        .orElseThrow();
  }

  /** Company-wide default Cloak privacy setting; defaults to {@code false}. */
  public boolean cloakDefault() {
    return db.queryOne("SELECT cloak_default FROM catalog", row -> row.integer(0) != 0)
        .orElse(false);
  }

  /** Company-wide RL training opt-in; fail-closed ({@code false}) until explicitly enabled. */
  public boolean rlOptIn() {
    return db.queryOne("SELECT rl_opt_in FROM catalog", row -> row.integer(0) != 0).orElse(false);
  }

  /** Company-wide daily spend ceiling in cents across all proactive runs; {@code 0} = unlimited. */
  public long dailyBudgetCents() {
    return db.queryOne("SELECT daily_budget_cents FROM catalog", row -> row.integer(0)).orElse(0L);
  }

  /** Company-wide kill switch pausing all interactive and proactive agents; defaults to false. */
  public boolean agentsPaused() {
    return isAgentsPaused(db);
  }

  /** Reads {@code catalog.agents_paused} on {@code db} in a single row lookup. */
  public static boolean isAgentsPaused(Sqlite db) {
    return db.queryOne("SELECT agents_paused FROM catalog", row -> row.integer(0) != 0)
        .orElse(false);
  }

  /** Optional display name of this company/box; empty until an admin sets one. */
  public Optional<String> name() {
    return db.queryOne("SELECT COALESCE(name, '') FROM catalog", row -> row.text(0))
        .filter(name -> !name.isBlank());
  }

  /**
   * Sets or clears ({@code null}) this box's display name (1–64 printable characters once trimmed).
   */
  public Optional<String> rename(String raw) {
    var validated = validateName(raw);
    db.execute("UPDATE catalog SET name = ?", validated);
    return Optional.ofNullable(validated);
  }

  private static String validateName(String raw) {
    if (raw == null) {
      return null;
    }
    for (var i = 0; i < raw.length(); i++) {
      if (Character.isISOControl(raw.charAt(i))) {
        throw new IllegalArgumentException("Server name must not contain control characters.");
      }
    }
    var trimmed = raw.strip();
    if (trimmed.isEmpty() || trimmed.length() > NAME_MAX) {
      throw new IllegalArgumentException(
          "Server name must be between 1 and " + NAME_MAX + " characters.");
    }
    return trimmed;
  }

  /** Optional stored company logo PNG and its 16-char hex ETag; empty until an admin sets one. */
  public Optional<Logo> logo() {
    return db.queryOne(
        "SELECT logo, logo_etag FROM catalog WHERE logo IS NOT NULL AND logo_etag IS NOT NULL",
        row -> new Logo(row.bytes(0), row.text(1)));
  }

  /** Optional ETag of the stored company logo; empty until an admin sets one. */
  public Optional<String> logoEtag() {
    return db.queryOne("SELECT COALESCE(logo_etag, '') FROM catalog", row -> row.text(0))
        .filter(etag -> !etag.isEmpty());
  }

  /**
   * Validates and stores a square PNG company logo (32–1024 px, at most 256 KiB), computing its
   * 16-character lowercase hex SHA-256 ETag.
   */
  public Logo setLogo(byte[] png) {
    var etag = validateAndHashLogo(png);
    db.execute("UPDATE catalog SET logo = ?, logo_etag = ?", png, etag);
    return new Logo(png, etag);
  }

  /** Clears any stored company logo. */
  public void clearLogo() {
    db.execute("UPDATE catalog SET logo = NULL, logo_etag = NULL");
  }

  /**
   * Atomically updates the display name and appends a company-wide {@code server.changed} event
   * only when the stored server metadata actually changed.
   */
  public Positioned<Metadata> updateName(String raw, StreamLog streamLog, InstantSource clock) {
    return updateSettings(true, raw, null, null, streamLog, clock);
  }

  /**
   * Atomically updates any combination of display name, {@code cloak_default}, and {@code
   * rl_opt_in} and appends a company-wide {@code server.changed} event only when the stored server
   * metadata actually changed.
   */
  public Positioned<Metadata> updateSettings(
      boolean hasName,
      String rawName,
      Boolean cloakDefault,
      Boolean rlOptIn,
      StreamLog streamLog,
      InstantSource clock) {
    return updateSettings(hasName, rawName, cloakDefault, rlOptIn, null, streamLog, clock);
  }

  /**
   * Atomically updates any combination of display name, {@code cloak_default}, {@code rl_opt_in},
   * and {@code daily_budget_cents} and appends a company-wide {@code server.changed} event only
   * when the stored server metadata actually changed.
   */
  public Positioned<Metadata> updateSettings(
      boolean hasName,
      String rawName,
      Boolean cloakDefault,
      Boolean rlOptIn,
      Long dailyBudgetCents,
      StreamLog streamLog,
      InstantSource clock) {
    return updateSettings(
        hasName, rawName, cloakDefault, rlOptIn, dailyBudgetCents, null, streamLog, clock);
  }

  /**
   * Atomically updates any combination of display name, {@code cloak_default}, {@code rl_opt_in},
   * {@code daily_budget_cents}, and {@code agents_paused} and appends a company-wide {@code
   * server.changed} event only when the stored server metadata actually changed.
   */
  public Positioned<Metadata> updateSettings(
      boolean hasName,
      String rawName,
      Boolean cloakDefault,
      Boolean rlOptIn,
      Long dailyBudgetCents,
      Boolean agentsPaused,
      StreamLog streamLog,
      InstantSource clock) {
    Objects.requireNonNull(streamLog, "streamLog");
    Objects.requireNonNull(clock, "clock");
    var validatedName = hasName ? validateName(rawName) : null;
    if (dailyBudgetCents != null && (dailyBudgetCents < 0L || dailyBudgetCents > 100_000_000L)) {
      throw new IllegalArgumentException("daily_budget_cents must be between 0 and 100000000.");
    }
    return db.transaction(
        () -> {
          var before = metadata();
          var nextName = hasName ? validatedName : before.name();
          var nextCloak = cloakDefault != null ? cloakDefault : before.cloakDefault();
          var nextRl = rlOptIn != null ? rlOptIn : before.rlOptIn();
          var nextDaily = dailyBudgetCents != null ? dailyBudgetCents : before.dailyBudgetCents();
          var nextPaused = agentsPaused != null ? agentsPaused : before.agentsPaused();
          if (Objects.equals(before.name(), nextName)
              && before.cloakDefault() == nextCloak
              && before.rlOptIn() == nextRl
              && before.dailyBudgetCents() == nextDaily
              && before.agentsPaused() == nextPaused) {
            return new Positioned<>(before, streamLog.position());
          }
          db.execute(
              "UPDATE catalog SET name = ?, cloak_default = ?, rl_opt_in = ?,"
                  + " daily_budget_cents = ?, agents_paused = ?",
              nextName,
              nextCloak ? 1 : 0,
              nextRl ? 1 : 0,
              nextDaily,
              nextPaused ? 1 : 0);
          var after =
              new Metadata(
                  before.id(),
                  nextName,
                  before.logoEtag(),
                  nextCloak,
                  nextRl,
                  nextDaily,
                  nextPaused);
          emitServerChanged(db, streamLog, after, clock.instant());
          return new Positioned<>(after, streamLog.position());
        });
  }

  /**
   * Atomically updates the company logo and appends a company-wide {@code server.changed} event
   * only when the stored server metadata actually changed.
   */
  public Positioned<Metadata> updateLogo(byte[] png, StreamLog streamLog, InstantSource clock) {
    Objects.requireNonNull(streamLog, "streamLog");
    Objects.requireNonNull(clock, "clock");
    var etag = validateAndHashLogo(png);
    return db.transaction(
        () -> {
          var before = metadata();
          if (Objects.equals(before.logoEtag(), etag)) {
            return new Positioned<>(before, streamLog.position());
          }
          db.execute("UPDATE catalog SET logo = ?, logo_etag = ?", png, etag);
          var after =
              new Metadata(
                  before.id(),
                  before.name(),
                  etag,
                  before.cloakDefault(),
                  before.rlOptIn(),
                  before.dailyBudgetCents(),
                  before.agentsPaused());
          emitServerChanged(db, streamLog, after, clock.instant());
          return new Positioned<>(after, streamLog.position());
        });
  }

  /**
   * Atomically clears the company logo and appends a company-wide {@code server.changed} event only
   * when a logo was actually cleared.
   */
  public Positioned<Metadata> removeLogo(StreamLog streamLog, InstantSource clock) {
    Objects.requireNonNull(streamLog, "streamLog");
    Objects.requireNonNull(clock, "clock");
    return db.transaction(
        () -> {
          var before = metadata();
          if (before.logoEtag() == null) {
            return new Positioned<>(before, streamLog.position());
          }
          clearLogo();
          var after =
              new Metadata(
                  before.id(),
                  before.name(),
                  null,
                  before.cloakDefault(),
                  before.rlOptIn(),
                  before.dailyBudgetCents(),
                  before.agentsPaused());
          emitServerChanged(db, streamLog, after, clock.instant());
          return new Positioned<>(after, streamLog.position());
        });
  }

  private static String validateAndHashLogo(byte[] png) {
    validatePng(png);
    return Secrets.hash(png).substring(0, ETAG_HEX_LENGTH);
  }

  private static void emitServerChanged(Sqlite db, StreamLog streamLog, Metadata meta, Instant at) {
    var dailySpentCents = DailySpend.companyDailySpentCents(db, at);
    streamLog.append(
        StreamLog.Audience.company(),
        StreamLog.EventType.SERVER_CHANGED,
        Map.of(
            "server",
            MessagingObjects.serverObject(
                meta.id(),
                meta.name(),
                meta.logoEtag(),
                meta.cloakDefault(),
                meta.rlOptIn(),
                meta.dailyBudgetCents(),
                meta.agentsPaused(),
                dailySpentCents)),
        at);
  }

  private static void validatePng(byte[] png) {
    if (png == null || png.length < MIN_PNG_LENGTH || png.length > LOGO_MAX_BYTES) {
      throw new IllegalArgumentException(INVALID_LOGO);
    }
    if (!Arrays.equals(png, 0, PNG_SIGNATURE.length, PNG_SIGNATURE, 0, PNG_SIGNATURE.length)) {
      throw new IllegalArgumentException(INVALID_LOGO);
    }
    if (bigEndianInt(png, 8) != IHDR_DATA_LENGTH || bigEndianInt(png, 12) != IHDR_TYPE) {
      throw new IllegalArgumentException(INVALID_LOGO);
    }
    var width = bigEndianInt(png, 16);
    var height = bigEndianInt(png, 20);
    if (width != height || width < LOGO_MIN_PX || width > LOGO_MAX_PX) {
      throw new IllegalArgumentException(INVALID_LOGO);
    }
    var offset = 8;
    var seenIend = false;
    while (offset < png.length) {
      if (offset + 12 > png.length) {
        throw new IllegalArgumentException(INVALID_LOGO);
      }
      if (!isAsciiLetters(png, offset + 4)) {
        throw new IllegalArgumentException(INVALID_LOGO);
      }
      var chunkLen = Integer.toUnsignedLong(bigEndianInt(png, offset));
      var chunkType = bigEndianInt(png, offset + 4);
      if (offset > 8 && chunkType == IHDR_TYPE) {
        throw new IllegalArgumentException(INVALID_LOGO);
      }
      var next = offset + 12L + chunkLen;
      if (next > png.length) {
        throw new IllegalArgumentException(INVALID_LOGO);
      }
      if (chunkType == IEND_TYPE) {
        if (chunkLen != 0L || next != png.length) {
          throw new IllegalArgumentException(INVALID_LOGO);
        }
        seenIend = true;
        break;
      }
      offset = (int) next;
    }
    if (!seenIend) {
      throw new IllegalArgumentException(INVALID_LOGO);
    }
  }

  private static boolean isAsciiLetters(byte[] bytes, int offset) {
    for (var i = 0; i < 4; i++) {
      var b = bytes[offset + i] & 0xFF;
      if ((b < 'A' || b > 'Z') && (b < 'a' || b > 'z')) {
        return false;
      }
    }
    return true;
  }

  private static int bigEndianInt(byte[] bytes, int offset) {
    return ((bytes[offset] & 0xFF) << 24)
        | ((bytes[offset + 1] & 0xFF) << 16)
        | ((bytes[offset + 2] & 0xFF) << 8)
        | (bytes[offset + 3] & 0xFF);
  }

  /** The catalog of the main database this node syncs with; empty until a round records one. */
  public Optional<String> main() {
    return db.queryOne("SELECT COALESCE(main, '') FROM catalog", row -> row.text(0))
        .filter(main -> !main.isEmpty());
  }

  /**
   * Records {@code offered} as main's catalog unless one is recorded already, and returns the one
   * recorded: {@code offered} itself only when it is the database this node synced with.
   */
  public String recordMain(String offered) {
    Strings.requireNonBlank(offered, "catalog");
    db.execute("UPDATE catalog SET main = ? WHERE main IS NULL", offered);
    return main().orElseThrow();
  }

  /** Forgets main's catalog: a box that is no longer a node synced with no main database. */
  public void forgetMain() {
    db.execute("UPDATE catalog SET main = NULL");
  }
}
