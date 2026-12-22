/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.config.ApnsConfig;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.webauthn.RegisteredCredential;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;

class DeviceStoreTest {

  private static final String TOKEN_A =
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
  private static final String TOKEN_B =
      "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210";

  @Test
  void upsertsReclaimsTokenEnforcesCapAndDeletesDevices() {
    var now = new AtomicReference<>(Instant.parse("2026-12-21T12:00:00Z"));
    InstantSource clock = now::get;
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var fdes = new FdeStore(db);
      var ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
      var bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
      var devices = new DeviceStore(db, clock);

      assertFalse(devices.hasAnyDevices());

      var registered =
          devices.upsert(
              ada,
              "iphone-1",
              "iOS",
              TOKEN_A.toUpperCase(),
              "PRODUCTION",
              "sh.standardapplied.sail");
      assertEquals("ios", registered.platform());
      assertEquals(TOKEN_A, registered.token());
      assertEquals("production", registered.environment());
      assertTrue(devices.hasAnyDevices());
      assertEquals(1, devices.listForPerson(ada).size());

      // Same physical phone signs in as Bob: token is atomically reclaimed from Ada.
      now.set(now.get().plusSeconds(10));
      devices.upsert(bob, "iphone-bob", "ios", TOKEN_A, "development", "sh.standardapplied.sail");
      assertEquals(0, devices.listForPerson(ada).size());
      assertEquals(1, devices.listForPerson(bob).size());

      // Invalid token deletion removes Bob's row cleanly.
      assertEquals(1, devices.deleteByToken(TOKEN_A));
      assertFalse(devices.hasAnyDevices());

      // Per-person cap evicts stalest device on overflow.
      for (var i = 0; i < DeviceStore.MAX_DEVICES_PER_PERSON + 2; i++) {
        now.set(now.get().plusSeconds(1));
        var token = "%064x".formatted(i + 1);
        devices.upsert(ada, "dev-" + i, "ios", token, "production", "sh.standardapplied.sail");
      }
      assertEquals(DeviceStore.MAX_DEVICES_PER_PERSON, devices.listForPerson(ada).size());
      assertTrue(devices.delete(ada, "dev-" + (DeviceStore.MAX_DEVICES_PER_PERSON + 1)));
      assertFalse(devices.delete(ada, "nonexistent"));

      // Validation refusals.
      assertThrows(
          IllegalArgumentException.class,
          () ->
              devices.upsert(
                  ada, " iphone-1 ", "ios", TOKEN_B, "production", "sh.standardapplied.sail"));
      assertThrows(
          IllegalArgumentException.class,
          () ->
              devices.upsert(
                  ada, "bad/id", "ios", TOKEN_B, "production", "sh.standardapplied.sail"));
      assertThrows(
          IllegalArgumentException.class,
          () ->
              devices.upsert(
                  ada, "d1", "android", TOKEN_B, "production", "sh.standardapplied.sail"));
      assertThrows(
          IllegalArgumentException.class,
          () ->
              devices.upsert(ada, "d1", "ios", "not-hex", "production", "sh.standardapplied.sail"));
      assertThrows(
          IllegalArgumentException.class,
          () -> devices.upsert(ada, "d1", "ios", TOKEN_B, "staging", "sh.standardapplied.sail"));
      assertThrows(
          IllegalArgumentException.class,
          () -> devices.upsert(ada, "d1", "ios", TOKEN_B, "production", "invalid"));
    }
  }

  @Test
  void apnsConfigValidatesAndRoundTripsThroughHostYaml() {
    var apns =
        new ApnsConfig(
            "ABC123DEF4",
            ApnsConfig.DEFAULT_TEAM_ID,
            "/etc/sail/AuthKey_ABC123DEF4.p8",
            ApnsConfig.DEFAULT_TOPIC);
    assertTrue(apns.isConfigured());
    assertFalse(ApnsConfig.disabled().isConfigured());

    var host =
        new HostYaml(
                "dir",
                "devpool",
                null,
                "incusbr0",
                "singlr-base",
                "ubuntu/24.04",
                "6.0",
                "127.0.0.1",
                "2026-12-21T00:00:00Z")
            .withApns(apns);
    var parsed = HostYaml.fromMap(host.toMap());
    assertEquals(apns, parsed.apns());

    assertThrows(
        IllegalArgumentException.class,
        () ->
            new ApnsConfig("short", ApnsConfig.DEFAULT_TEAM_ID, "/a.p8", ApnsConfig.DEFAULT_TOPIC));
    assertThrows(
        IllegalArgumentException.class,
        () -> new ApnsConfig("ABC123DEF4", "bad-team", "/a.p8", ApnsConfig.DEFAULT_TOPIC));
    assertThrows(
        IllegalArgumentException.class,
        () -> new ApnsConfig("ABC123DEF4", ApnsConfig.DEFAULT_TEAM_ID, "/a.p8", "notabundle"));
  }

  @Test
  void bindsDevicesToSessionOrTokenDropsOnRevocationAndHidesAndPrunesExpired() {
    var now = new AtomicReference<>(Instant.parse("2026-12-21T12:00:00Z"));
    InstantSource clock = now::get;
    var priorClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(now.get(), ZoneOffset.UTC);
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var fdes = new FdeStore(db);
      var sessions = new AuthSessionStore(db);
      var tokens = new TokenStore(db);
      var devices = new DeviceStore(db, clock);

      var ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
      var bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();

      // 1. Session revoke immediately deletes bound device.
      var sess1 = sessions.create(ada, Duration.ofHours(1));
      devices.upsert(
          ada,
          "iphone-s1",
          "ios",
          TOKEN_A,
          "production",
          "sh.standardapplied.sail",
          Secrets.hash(sess1.token()));
      assertEquals(1, devices.listForPerson(ada).size());
      assertTrue(devices.hasAnyDevices());

      assertTrue(sessions.revoke(sess1.token()));
      assertEquals(0, devices.listForPerson(ada).size());
      assertFalse(devices.hasAnyDevices());
      assertEquals(
          0L,
          db.queryOne("SELECT COUNT(*) FROM person_devices", row -> row.integer(0)).orElseThrow());

      // 2. Passkey revocation (revokeMintedBy) drops devices bound to that passkey's sessions.
      var credId = "passkey-cred-1".getBytes(StandardCharsets.UTF_8);
      new WebauthnCredentialStore(db)
          .save(
              new RegisteredCredential(credId, new byte[] {9}, -7, 0, null, false, false),
              ada,
              "k");
      var passkeySess = sessions.createSignedInWith(ada, credId, Duration.ofHours(1)).orElseThrow();
      devices.upsert(
          ada,
          "iphone-pk",
          "ios",
          TOKEN_A,
          "production",
          "sh.standardapplied.sail",
          Secrets.hash(passkeySess.token()));
      assertEquals(1, devices.listForPerson(ada).size());
      assertEquals(1, sessions.revokeMintedBy(credId));
      assertEquals(0, devices.listForPerson(ada).size());

      // 3. Re-registering same device under a new session rebinds credential_hash so revoking old
      // session leaves the device active.
      var oldSess = sessions.create(ada, Duration.ofHours(1));
      var newSess = sessions.create(ada, Duration.ofHours(1));
      devices.upsert(
          ada,
          "iphone-rebind",
          "ios",
          TOKEN_A,
          "production",
          "sh.standardapplied.sail",
          Secrets.hash(oldSess.token()));
      devices.upsert(
          ada,
          "iphone-rebind",
          "ios",
          TOKEN_A,
          "production",
          "sh.standardapplied.sail",
          Secrets.hash(newSess.token()));
      assertTrue(sessions.revoke(oldSess.token()));
      assertEquals(1, devices.listForPerson(ada).size());
      assertEquals(1, sessions.revokeForFde(ada));
      assertEquals(0, devices.listForPerson(ada).size());

      // 4. API token revoke drops bound device; expired session & expired token are hidden
      // immediately even before sweep and pruned by ExpiredRowSweeper.
      var tokLive = tokens.create("phone-live", "member", ada, null);
      var tokExp = tokens.create("phone-exp", "member", ada, Duration.ofMinutes(10));
      var sessExp = sessions.create(bob, Duration.ofMinutes(5));
      devices.upsert(
          ada,
          "dev-tok-live",
          "ios",
          TOKEN_A,
          "production",
          "sh.standardapplied.sail",
          Secrets.hash(tokLive.token()));
      devices.upsert(
          ada,
          "dev-tok-exp",
          "ios",
          TOKEN_B,
          "production",
          "sh.standardapplied.sail",
          Secrets.hash(tokExp.token()));
      devices.upsert(
          bob,
          "dev-sess-exp",
          "ios",
          "%064x".formatted(99),
          "production",
          "sh.standardapplied.sail",
          Secrets.hash(sessExp.token()));
      assertEquals(2, devices.listForPerson(ada).size());
      assertEquals(1, devices.listForPerson(bob).size());

      // Advance past expiry without sweeping yet: expired credentials are immediately invisible.
      now.set(now.get().plus(Duration.ofMinutes(15)));
      DateTimeUtils.clock = Clock.fixed(now.get(), ZoneOffset.UTC);
      assertEquals(1, devices.listForPerson(ada).size());
      assertEquals("dev-tok-live", devices.listForPerson(ada).getFirst().deviceId());
      assertEquals(0, devices.listForPerson(bob).size());
      assertTrue(devices.hasAnyDevices());

      // ExpiredRowSweeper deletes expired sessions, tokens, and their bound person_devices rows.
      var swept = ExpiredRowSweeper.sweep(db);
      assertTrue(swept >= 4, "expected expired session + token + 2 bound devices swept: " + swept);
      assertEquals(
          1L,
          db.queryOne("SELECT COUNT(*) FROM person_devices", row -> row.integer(0)).orElseThrow());

      // Revoking the live API token removes its bound device immediately.
      assertTrue(tokens.revoke("phone-live"));
      assertEquals(0, devices.listForPerson(ada).size());
      assertFalse(devices.hasAnyDevices());

      // 5. Disabling a person (personEnded) drops all their devices (including legacy unbound).
      devices.upsert(
          ada, "legacy-unbound", "ios", TOKEN_A, "production", "sh.standardapplied.sail");
      assertEquals(1, devices.listForPerson(ada).size());
      fdes.disableUnlisted(List.of("bob"), "bob");
      assertEquals(0, devices.listForPerson(ada).size());
      assertFalse(devices.hasAnyDevices());
    } finally {
      DateTimeUtils.clock = priorClock;
    }
  }
}
