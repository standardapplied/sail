/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.ComputerMaker;
import ai.singlr.sail.engine.PersonAuthBundle;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Tests {@link PersonAuthBundle} security/freshness invariants (AUTH-2) and {@link
 * CompositeComputerMaker} offline/revoked runner lifecycle protection.
 */
class RunnerAuthAndLifecycleParityTest {

  @TempDir Path tempDir;

  private Sqlite db;
  private RunnerStore runners;
  private RunnerRegistry registry;
  private String admin;
  private String threadId;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    InstantSource clock = () -> Instant.parse("2026-12-20T12:00:00Z");
    var fdes = new FdeStore(db);
    admin = fdes.add("admin", "Admin", "admin@example.com", "admin").id();
    var ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    runners = new RunnerStore(db, log, clock);
    var channels = new ChannelStore(db, log);
    var ch = channels.createChannel(ada, "cli-auth", "eng").value();
    var threads = new ThreadStore(db, log);
    threadId =
        threads
            .createThread(
                ada,
                ch.id(),
                "c-auth",
                "Remote Auth",
                "hi",
                ThreadStore.Visibility.CHANNEL,
                null,
                null)
            .value()
            .id();
    db.execute(
        "INSERT INTO thread_computers"
            + " (thread_id, project, workspace, state, shared, since, attempt)"
            + " VALUES (?1, 'acme', 'ws-1', 'running', 0, ?2, 1)",
        threadId,
        clock.instant());
    registry = RunnerRegistry.defaultSinks(runners::markOffline);
  }

  @AfterEach
  void tearDown() {
    if (registry != null) {
      registry.closeAll();
    }
    if (db != null) {
      db.close();
    }
  }

  @Test
  void personAuthBundleEnforcesAllowlistSymlinkRefusalAndFreshness() throws Exception {
    var src = tempDir.resolve("auth-src");
    var dst = tempDir.resolve("auth-dst");
    Files.createDirectories(src.resolve(".claude"));
    Files.writeString(src.resolve(".claude/.credentials.json"), "{\"tok\":\"v1\"}");
    Files.writeString(src.resolve("evil.txt"), "should-not-be-packed");
    var secretOutside = tempDir.resolve("outside.txt");
    Files.writeString(secretOutside, "secret");
    Files.createSymbolicLink(src.resolve(".claude.json"), secretOutside);

    var packed = PersonAuthBundle.pack(src);
    assertEquals(Set.of(".claude/.credentials.json"), packed.keySet());

    assertEquals(1, PersonAuthBundle.unpack(dst, packed));
    assertEquals("{\"tok\":\"v1\"}", Files.readString(dst.resolve(".claude/.credentials.json")));

    var dstFile = dst.resolve(".claude/.credentials.json");
    Files.writeString(dstFile, "{\"tok\":\"newer\"}");
    Files.setLastModifiedTime(dstFile, FileTime.from(Instant.now().plusSeconds(120)));
    assertEquals(0, PersonAuthBundle.unpack(dst, packed));
    assertEquals("{\"tok\":\"newer\"}", Files.readString(dstFile));

    assertEquals(
        0,
        PersonAuthBundle.unpack(
            dst, Map.of("../escape.txt", Map.of("b64", "aGk=", "mtime", 9999999999L))));
    assertFalse(Files.exists(tempDir.resolve("escape.txt")));

    assertEquals(
        0,
        PersonAuthBundle.unpack(
            dst,
            Map.of(
                ".claude/.credentials.json", Map.of("b64", "aGk=", "mtime", 0L),
                ".codex/auth.json/sub", Map.of("b64", "aGk=", "mtime", 9999999999L))));
    assertEquals("{\"tok\":\"newer\"}", Files.readString(dstFile));
    assertFalse(Files.exists(dst.resolve(".codex/auth.json/sub")));
  }

  @Test
  void localWorkspaceFilesRejectInternalMetadataAndPorcelainZHandlesNewlines() throws Exception {
    var root = tempDir.resolve("mac-ws");
    var exec = new PersonalMacComputerExecutor(root);
    exec.bringUp("acme", "ws-docs", threadId, "Docs", false, Map.of());
    var ws = exec.workspaceDirectory("acme", "ws-docs").orElseThrow();
    Files.createDirectories(ws.resolve(".git"));
    Files.createDirectories(ws.resolve(".sail"));
    Files.writeString(ws.resolve(".git/config"), "[core]\n");
    Files.writeString(ws.resolve(".sail/mcp.json"), "{}");
    Files.writeString(ws.resolve("README.md"), "hello");
    assertInstanceOf(
        ai.singlr.sail.engine.DocumentBackend.FileRead.Missing.class,
        LocalWorkspaceFiles.readCurrent(exec, "acme", "ws-docs", ".git/config", 1024));
    assertInstanceOf(
        ai.singlr.sail.engine.DocumentBackend.FileRead.Missing.class,
        LocalWorkspaceFiles.readCurrent(exec, "acme", "ws-docs", ".sail/mcp.json", 1024));
    assertInstanceOf(
        ai.singlr.sail.engine.DocumentBackend.FileRead.Missing.class,
        LocalWorkspaceFiles.readCurrent(exec, "acme", "ws-docs", ".sail-thread", 1024));
    assertInstanceOf(
        ai.singlr.sail.engine.DocumentBackend.FileRead.Present.class,
        LocalWorkspaceFiles.readCurrent(exec, "acme", "ws-docs", "README.md", 1024));

    var uncommitted = new java.util.ArrayList<String>();
    var untracked = new java.util.ArrayList<String>();
    byte[] porcelain =
        ("?? weird\nENDREPO\0R  new.txt\0old.txt\0 M changed.txt\0")
            .getBytes(java.nio.charset.StandardCharsets.UTF_8);
    RemoteGitHoldingsParser.parsePorcelainZ(porcelain, uncommitted, untracked);
    assertEquals(java.util.List.of("weird\nENDREPO"), untracked);
    assertEquals(java.util.List.of("R  new.txt", " M changed.txt"), uncommitted);
  }

  @Test
  void dispatchConnectedRunsOffCallerThread() throws Exception {
    var caller = Thread.currentThread();
    var listenerThread = new java.util.concurrent.atomic.AtomicReference<Thread>();
    var latch = new java.util.concurrent.CountDownLatch(1);
    registry.setOnConnect(
        id -> {
          listenerThread.set(Thread.currentThread());
          latch.countDown();
        });
    registry.dispatchConnected("runner-async");
    assertTrue(latch.await(5, java.util.concurrent.TimeUnit.SECONDS));
    assertFalse(caller.equals(listenerThread.get()));
  }

  @Test
  void compositeComputerMakerMarksOfflineRunnersUnreachableAndAllowsRevokedDelete()
      throws Exception {
    var enrolled =
        runners.enroll("hetzner-offline", RunnerStore.Kind.CLOUD_INCUS, null, 16, admin).value();
    var runnerId = enrolled.runner().id();
    runners.assignRunner(threadId, runnerId);

    ComputerMaker local =
        new ComputerMaker() {
          @Override
          public boolean hasProject(String project) {
            return true;
          }

          @Override
          public Readiness readiness(String project) {
            return new Unavailable("no local incus");
          }

          @Override
          public String bringUp(Place place, String tid, String title, boolean shared) {
            return "local";
          }

          @Override
          public Seen seen() {
            return new Seen(Map.of(), Set.of(), Set.of(), Map.of(), Optional.empty());
          }

          @Override
          public Ends ends() {
            throw new AssertionError("local ends should not run");
          }

          @Override
          public boolean rest(Place place, String tid) {
            return true;
          }

          @Override
          public Optional<Kept> retire(Place place, String tid) {
            return Optional.empty();
          }
        };

    var composite = new CompositeComputerMaker(local, runners, registry);
    var seen = composite.seen();
    assertTrue(seen.unreachableRunners().contains(runnerId));
    assertInstanceOf(ComputerMaker.RunnerUnavailable.class, composite.readiness("acme", runnerId));

    runners.revoke(runnerId);
    var place = new ComputerMaker.Place("acme", "ws-1");
    var whose = new ComputerMaker.Whose(threadId, null);
    var holdings = composite.ends().holdings(place, whose);
    assertTrue(holdings.unread().isPresent());
    composite.ends().delete(place, whose, h -> h.unread().isPresent());
    assertTrue(runners.runnerOfThread(threadId).isEmpty());
  }
}
