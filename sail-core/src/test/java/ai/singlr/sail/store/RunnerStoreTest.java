/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class RunnerStoreTest {

  private static final Instant T0 = Instant.parse("2026-12-14T10:00:00Z");

  private Sqlite db;
  private StreamLog log;
  private FdeStore fdes;
  private RunnerStore runners;
  private String ada;
  private String bob;
  private String admin;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    log = new StreamLog(db, StreamLog.Listener.NONE);
    fdes = new FdeStore(db);
    runners = new RunnerStore(db, log, Clock.fixed(T0, ZoneOffset.UTC));
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    admin = fdes.add("admin", "Admin", "admin@example.com", "admin").id();
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void enrollStoresSha256HashNeverPlaintextAndAuthenticatesUntilRevoked() {
    var enrolled = runners.enroll("Ada's MacBook", RunnerStore.Kind.PERSONAL_MAC, ada, 4, ada);
    var runner = enrolled.value().runner();
    var token = enrolled.value().token();

    assertTrue(token.startsWith("sail_run_"));
    assertEquals("Ada's MacBook", runner.name());
    assertEquals(RunnerStore.Kind.PERSONAL_MAC, runner.kind());
    assertEquals(ada, runner.ownerId());
    assertEquals(RunnerStore.Status.OFFLINE, runner.status());
    assertEquals(4, runner.maxComputers());
    assertFalse(runner.toObject().containsKey("token_hash"));

    var storedHash =
        db.queryOne("SELECT token_hash FROM runners WHERE id = ?", row -> row.text(0), runner.id())
            .orElseThrow();
    assertFalse(storedHash.equals(token), "plaintext token is never stored");
    assertEquals(64, storedHash.length(), "SHA-256 hex digest is 64 chars");

    assertEquals(Optional.of(runner), runners.authenticate(token));
    assertEquals(Optional.empty(), runners.authenticate("wrong-token"));
    assertEquals(Optional.empty(), runners.authenticate(" "));

    var revoked = runners.revoke(runner.id());
    assertTrue(revoked.isPresent());
    assertEquals(Optional.empty(), runners.authenticate(token));
    assertEquals(Optional.empty(), runners.findById(runner.id()));
    assertEquals(Optional.empty(), runners.revoke(runner.id()));
  }

  @Test
  void visibilityAndStreamReplayKeepPersonalMacStrictlyPrivateEvenFromAdmins() {
    var start = log.position();
    var cloud =
        runners.enroll("hetzner-zfs-1", RunnerStore.Kind.CLOUD_INCUS, null, 16, admin).value();
    var adaMac = runners.enroll("ada-mac", RunnerStore.Kind.PERSONAL_MAC, ada, 2, ada).value();
    var bobMac = runners.enroll("bob-mac", RunnerStore.Kind.PERSONAL_MAC, bob, 2, bob).value();

    assertEquals(
        List.of(cloud.runner().id(), adaMac.runner().id()),
        runners.listVisible(ada).value().stream().map(RunnerStore.Runner::id).toList());
    assertEquals(
        List.of(cloud.runner().id(), bobMac.runner().id()),
        runners.listVisible(bob).value().stream().map(RunnerStore.Runner::id).toList());
    assertEquals(
        List.of(cloud.runner().id()),
        runners.listVisible(admin).value().stream().map(RunnerStore.Runner::id).toList(),
        "admin sees cloud runners only, never another person's personal_mac");

    var upTo = log.position();
    var adaEvents = log.page(ada, start, upTo);
    var bobEvents = log.page(bob, start, upTo);
    var adminEvents = log.page(admin, start, upTo);

    assertEquals(2, adaEvents.size());
    assertTrue(adaEvents.stream().anyMatch(e -> e.payload().contains(cloud.runner().id())));
    assertTrue(adaEvents.stream().anyMatch(e -> e.payload().contains(adaMac.runner().id())));
    assertFalse(adaEvents.stream().anyMatch(e -> e.payload().contains(bobMac.runner().id())));

    assertEquals(2, bobEvents.size());
    assertTrue(bobEvents.stream().anyMatch(e -> e.payload().contains(cloud.runner().id())));
    assertTrue(bobEvents.stream().anyMatch(e -> e.payload().contains(bobMac.runner().id())));
    assertFalse(bobEvents.stream().anyMatch(e -> e.payload().contains(adaMac.runner().id())));

    assertEquals(1, adminEvents.size(), "admin replay sees only cloud runner event");
    assertTrue(adminEvents.getFirst().payload().contains(cloud.runner().id()));
    assertNull(adminEvents.getFirst().personId());
  }

  @Test
  void boringSchedulerPicksOnlineCloudRunnerWithFewestActiveComputersAndFallsBackWhenEmpty() {
    assertEquals(
        Optional.empty(),
        runners.pickCloudRunner(),
        "no cloud runners registered -> fallback to local box Incus");

    var mac =
        runners.enroll("ada-mac", RunnerStore.Kind.PERSONAL_MAC, ada, 8, ada).value().runner();
    runners.markOnline(mac.id(), "darwin", "aarch64", "{}", 0);
    assertEquals(
        Optional.empty(),
        runners.pickCloudRunner(),
        "personal_mac runners are never scheduled as cloud runners");

    var r1 =
        runners.enroll("node-1", RunnerStore.Kind.CLOUD_INCUS, null, 4, admin).value().runner();
    var r2 =
        runners.enroll("node-2", RunnerStore.Kind.CLOUD_INCUS, null, 4, admin).value().runner();
    var r3 =
        runners.enroll("node-3", RunnerStore.Kind.CLOUD_INCUS, null, 2, admin).value().runner();

    assertEquals(Optional.empty(), runners.pickCloudRunner(), "offline runners are skipped");

    runners.markOnline(r1.id(), "linux", "amd64", "{\"zfs\":true}", 3);
    runners.markOnline(r2.id(), "linux", "amd64", "{\"zfs\":true}", 1);
    runners.markOnline(r3.id(), "linux", "amd64", "{\"zfs\":true}", 2);

    assertEquals(r2.id(), runners.pickCloudRunner().orElseThrow().id());

    runners.heartbeat(r2.id(), 4, null);
    assertEquals(
        r1.id(),
        runners.pickCloudRunner().orElseThrow().id(),
        "r2 and r3 are at max_computers, so r1 (active=3 < max=4) is picked");

    runners.heartbeat(r1.id(), 4, null);
    assertEquals(Optional.empty(), runners.pickCloudRunner(), "all cloud runners at capacity");

    runners.heartbeat(r1.id(), 1, "{\"zfs\":true,\"gpu\":false}");
    runners.heartbeat(r2.id(), 1, null);
    var expectedTieWinner = r1.id().compareTo(r2.id()) < 0 ? r1.id() : r2.id();
    assertEquals(
        expectedTieWinner, runners.pickCloudRunner().orElseThrow().id(), "tie breaks by id ASC");

    runners.markAllOffline();
    assertEquals(Optional.empty(), runners.pickCloudRunner());
  }

  @Test
  void checkConstraintsAndValidationEnforceKindAndOwnerInvariants() {
    assertThrows(
        IllegalArgumentException.class,
        () -> runners.enroll("bad-mac", RunnerStore.Kind.PERSONAL_MAC, null, 4, ada));
    assertThrows(
        IllegalArgumentException.class,
        () -> runners.enroll("bad-cloud", RunnerStore.Kind.CLOUD_INCUS, ada, 4, admin));
    assertThrows(
        IllegalArgumentException.class,
        () -> runners.enroll("   ", RunnerStore.Kind.CLOUD_INCUS, null, 4, admin));
    assertThrows(
        IllegalArgumentException.class,
        () -> runners.enroll("bad-limit", RunnerStore.Kind.CLOUD_INCUS, null, 0, admin));

    assertThrows(
        SqliteException.class,
        () ->
            db.execute(
                "INSERT INTO runners (id, name, kind, owner_id, token_hash, created_by, created_at)"
                    + " VALUES ('r_bad1', 'bad', 'personal_mac', NULL, 'h1', 'admin', 1)"));
    assertThrows(
        SqliteException.class,
        () ->
            db.execute(
                "INSERT INTO runners (id, name, kind, owner_id, token_hash, created_by, created_at)"
                    + " VALUES ('r_bad2', 'bad', 'cloud_incus', ?, 'h2', 'admin', 1)",
                ada));
  }

  @Test
  void threadRunnerAssignmentAndMetadataLifecycleWorkCleanly() {
    var channels = new ChannelStore(db, log);
    var threads = new ThreadStore(db, log);
    var ch = channels.createChannel(ada, "c-run", "eng").value();
    var thread =
        threads
            .createThread(
                ada, ch.id(), "t-run", "Build", "go", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var cloud =
        runners.enroll("node-a", RunnerStore.Kind.CLOUD_INCUS, null, null, admin).value().runner();
    assertEquals(RunnerStore.DEFAULT_MAX_COMPUTERS, cloud.maxComputers());

    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " VALUES (?, 'app', 'ws1', 'running', 0, ?)",
        thread.id(),
        T0);
    assertEquals(Optional.empty(), runners.runnerOfThread(thread.id()));
    runners.assignRunner(thread.id(), cloud.id());
    assertEquals(Optional.of(cloud.id()), runners.runnerOfThread(thread.id()));
    assertEquals(Optional.of(ada), runners.threadOwner(thread.id()));

    var online =
        runners.markOnline(cloud.id(), "linux", "amd64", "{\"incus\":true}", 2).orElseThrow();
    assertEquals(RunnerStore.Status.ONLINE, online.status());
    assertNotNull(online.lastSeen());
    assertEquals("linux", online.os());
    assertEquals("amd64", online.arch());

    var offline = runners.markOffline(cloud.id()).orElseThrow();
    assertEquals(RunnerStore.Status.OFFLINE, offline.status());
    assertEquals(Optional.empty(), runners.markOffline(cloud.id()));

    assertThrows(
        IllegalArgumentException.class,
        () -> runners.markOnline(cloud.id(), "x".repeat(65), "amd64", "{}", 0));
    assertThrows(
        IllegalArgumentException.class,
        () -> runners.markOnline(cloud.id(), "linux", "y".repeat(65), "{}", 0));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            runners.markOnline(
                cloud.id(), "linux", "amd64", "{\"k\":\"" + "z".repeat(17_000) + "\"}", 0));
    assertThrows(
        IllegalArgumentException.class,
        () -> runners.markOnline(cloud.id(), "linux", "amd64", "not-json", 0));
  }
}
