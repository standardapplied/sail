/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import java.util.regex.Pattern;

/**
 * Per-person APNs push notification device registrations ({@code person_devices}, schema
 * v1042–v1043). Upserting a token atomically reclaims it from any other person/device row so a
 * device signed into a different account never receives cross-account notifications, binds each row
 * to the authenticating credential hash so revocation or expiry drops it, and caps registrations
 * per person at {@value #MAX_DEVICES_PER_PERSON} (evicting the stalest device on overflow).
 */
public final class DeviceStore {

  public static final int MAX_DEVICES_PER_PERSON = 32;
  public static final String PLATFORM_IOS = "ios";
  public static final String ENV_DEVELOPMENT = "development";
  public static final String ENV_PRODUCTION = "production";

  private static final Pattern DEVICE_ID_PATTERN = Pattern.compile("[A-Za-z0-9._-]{1,128}");
  private static final Pattern HEX_TOKEN_PATTERN = Pattern.compile("[0-9a-f]{64,200}");
  private static final Pattern APP_PATTERN = Pattern.compile("[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+");
  private static final String LIVE_CREDENTIAL_SQL =
      """
      (credential_hash IS NULL
       OR EXISTS (
           SELECT 1 FROM sessions s
           WHERE s.token_hash = person_devices.credential_hash
             AND s.fde_id = person_devices.person_id
             AND s.expires_at >= ?
       )
       OR EXISTS (
           SELECT 1 FROM api_tokens t
           WHERE t.token_hash = person_devices.credential_hash
             AND (t.fde_id IS NULL OR t.fde_id = person_devices.person_id)
             AND (t.expires_at IS NULL OR t.expires_at >= ?)
       ))""";

  public record Device(
      String personId,
      String deviceId,
      String platform,
      String token,
      String environment,
      String app,
      Instant createdAt,
      Instant updatedAt) {}

  private final Sqlite db;
  private final InstantSource clock;

  public DeviceStore(Sqlite db, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  public static String requireValidDeviceId(String raw) {
    if (Strings.isBlank(raw)
        || !raw.equals(raw.strip())
        || !DEVICE_ID_PATTERN.matcher(raw).matches()) {
      throw new IllegalArgumentException(
          "device_id must be 1..128 characters matching [A-Za-z0-9._-]+ with no whitespace.");
    }
    return raw;
  }

  public static String requireValidPlatform(String raw) {
    var normalized = Strings.isBlank(raw) ? "" : raw.strip().toLowerCase(Locale.ROOT);
    if (!PLATFORM_IOS.equals(normalized)) {
      throw new IllegalArgumentException("platform must be 'ios'.");
    }
    return normalized;
  }

  public static String requireValidToken(String raw) {
    var normalized = Strings.isBlank(raw) ? "" : raw.strip().toLowerCase(Locale.ROOT);
    if (!HEX_TOKEN_PATTERN.matcher(normalized).matches()) {
      throw new IllegalArgumentException(
          "token must be a 64..200 character hexadecimal APNs device token.");
    }
    return normalized;
  }

  public static String requireValidEnvironment(String raw) {
    var normalized = Strings.isBlank(raw) ? "" : raw.strip().toLowerCase(Locale.ROOT);
    if (!ENV_DEVELOPMENT.equals(normalized) && !ENV_PRODUCTION.equals(normalized)) {
      throw new IllegalArgumentException("environment must be 'development' or 'production'.");
    }
    return normalized;
  }

  public static String requireValidApp(String raw) {
    var normalized = Strings.isBlank(raw) ? "" : raw.strip();
    if (normalized.length() > 128 || !APP_PATTERN.matcher(normalized).matches()) {
      throw new IllegalArgumentException(
          "app must be a reverse-DNS bundle identifier such as sh.standardapplied.sail.");
    }
    return normalized;
  }

  /** Registers or refreshes a push notification device for {@code personId}. */
  public Device upsert(
      String personId,
      String rawDeviceId,
      String rawPlatform,
      String rawToken,
      String rawEnvironment,
      String rawApp) {
    return upsert(personId, rawDeviceId, rawPlatform, rawToken, rawEnvironment, rawApp, null);
  }

  /**
   * Registers or refreshes a push notification device for {@code personId}, optionally binding it
   * to the SHA-256 hash of the authenticating session or API token so revocation or expiration
   * drops the device automatically.
   */
  public Device upsert(
      String personId,
      String rawDeviceId,
      String rawPlatform,
      String rawToken,
      String rawEnvironment,
      String rawApp,
      String credentialHash) {
    MessagingLimits.requirePersonId(personId, "Person id");
    var deviceId = requireValidDeviceId(rawDeviceId);
    var platform = requireValidPlatform(rawPlatform);
    var token = requireValidToken(rawToken);
    var environment = requireValidEnvironment(rawEnvironment);
    var app = requireValidApp(rawApp);
    var boundHash = Strings.isBlank(credentialHash) ? null : credentialHash.strip();
    return db.transaction(
        () -> {
          var now = clock.instant();
          db.execute(
              "DELETE FROM person_devices WHERE token = ? AND NOT (person_id = ? AND device_id = ?)",
              token,
              personId,
              deviceId);
          var existing =
              db.queryOne(
                  "SELECT created_at FROM person_devices WHERE person_id = ? AND device_id = ?",
                  row -> row.instant(0),
                  personId,
                  deviceId);
          if (existing.isEmpty()) {
            evictExcess(personId);
          }
          var createdAt = existing.orElse(now);
          db.execute(
              """
              INSERT INTO person_devices (
                  person_id, device_id, platform, token, environment, app, created_at, updated_at,
                  credential_hash)
              VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
              ON CONFLICT (person_id, device_id) DO UPDATE SET
                  platform = excluded.platform,
                  token = excluded.token,
                  environment = excluded.environment,
                  app = excluded.app,
                  updated_at = excluded.updated_at,
                  credential_hash = excluded.credential_hash""",
              personId,
              deviceId,
              platform,
              token,
              environment,
              app,
              createdAt,
              now,
              boundHash);
          return new Device(personId, deviceId, platform, token, environment, app, createdAt, now);
        });
  }

  /** Deletes {@code personId}'s registration for {@code rawDeviceId}. */
  public boolean delete(String personId, String rawDeviceId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    var deviceId = requireValidDeviceId(rawDeviceId);
    return db.transaction(
        () -> {
          db.execute(
              "DELETE FROM person_devices WHERE person_id = ? AND device_id = ?",
              personId,
              deviceId);
          return db.changes() > 0;
        });
  }

  /** Drops any registration holding an APNs token reported as gone or invalid. */
  public int deleteByToken(String token) {
    if (Strings.isBlank(token)) {
      return 0;
    }
    var normalized = token.strip().toLowerCase(Locale.ROOT);
    return db.transaction(
        () -> {
          db.execute("DELETE FROM person_devices WHERE token = ?", normalized);
          return db.changes();
        });
  }

  /**
   * Lists all active push devices for {@code personId}, newest updated first, excluding any device
   * whose bound session or API token has been revoked or expired.
   */
  public List<Device> listForPerson(String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    var now = clock.instant();
    return db.read(
        () ->
            db.query(
                "SELECT person_id, device_id, platform, token, environment, app, created_at,"
                    + " updated_at FROM person_devices WHERE person_id = ? AND "
                    + LIVE_CREDENTIAL_SQL
                    + " ORDER BY updated_at DESC, device_id ASC",
                DeviceStore::mapRow,
                personId,
                now,
                now));
  }

  /** Fast existence check used to decide whether background terminal relays should poll. */
  public boolean hasAnyDevices() {
    var now = clock.instant();
    return db.read(
        () ->
            db.queryOne(
                    "SELECT 1 FROM person_devices WHERE " + LIVE_CREDENTIAL_SQL + " LIMIT 1",
                    row -> row.integer(0),
                    now,
                    now)
                .isPresent());
  }

  /**
   * Deletes any credential-bound device whose session or API token is missing or expired; returns
   * how many rows were removed.
   */
  public int pruneExpired() {
    var now = clock.instant();
    return db.transaction(
        () -> {
          db.execute(
              "DELETE FROM person_devices WHERE credential_hash IS NOT NULL AND NOT "
                  + LIVE_CREDENTIAL_SQL,
              now,
              now);
          return db.changes();
        });
  }

  private void evictExcess(String personId) {
    db.execute(
        """
        DELETE FROM person_devices
        WHERE person_id = ? AND device_id IN (
            SELECT device_id FROM person_devices
            WHERE person_id = ?
            ORDER BY updated_at DESC, device_id ASC
            LIMIT -1 OFFSET ?
        )""",
        personId,
        personId,
        MAX_DEVICES_PER_PERSON - 1);
  }

  private static Device mapRow(Sqlite.Row row) {
    return new Device(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        row.text(4),
        row.text(5),
        row.instant(6),
        row.instant(7));
  }
}
