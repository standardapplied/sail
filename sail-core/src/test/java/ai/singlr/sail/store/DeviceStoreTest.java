/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.ApnsConfig;
import ai.singlr.sail.config.HostYaml;
import java.time.Instant;
import java.time.InstantSource;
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
}
