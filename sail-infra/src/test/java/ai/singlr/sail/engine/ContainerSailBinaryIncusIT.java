/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.mainloop.ApprovalPolicy;
import ai.singlr.sail.mainloop.CompanyActionScope;
import ai.singlr.sail.mainloop.CompanyStores;
import ai.singlr.sail.mainloop.SailCompanyActions;
import ai.singlr.sail.mainloop.SailCompanySocket;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Verifies against a real Incus daemon that {@link ContainerSailBinary} atomically syncs an ELF
 * binary to {@code /usr/local/bin/sail} (mode {@code 0755}, uid/gid {@code 0}), self-heals when the
 * binary is removed while its stamp remains, and that {@code dev} inside the container can round-
 * trip a scoped {@code SAIL_COMPANY_SOCKET} request over {@link CompanySocketMount}.
 */
class ContainerSailBinaryIncusIT extends AbstractIncusIT {

  private static final String CONTAINER = "sail-it-cli-sync";
  private Path shortRoot;

  @BeforeEach
  void setUp() throws Exception {
    ensureIncusOrSkip();
    shortRoot = Files.createTempDirectory(Path.of("/tmp").toRealPath(), "scit");
    launchPrepared(CONTAINER);
    step(
        "ensure dev user exists in " + CONTAINER,
        STEP_BOUND,
        () -> {
          var res =
              exec(
                  CONTAINER,
                  List.of(
                      "bash",
                      "-c",
                      "set -eu; userdel -r ubuntu 2>/dev/null || true;"
                          + " id -u dev >/dev/null 2>&1 || useradd -m -u 1000 -s /bin/bash dev;"
                          + " runuser -u dev -- mkdir -p /home/dev/.sail /home/dev/workspace"));
          assertTrue(res.ok(), "could not create dev user: " + res.stderr());
        });
  }

  @AfterEach
  void tearDown() {
    deleteContainerQuietly(CONTAINER);
    if (shortRoot != null) {
      deleteRecursively(shortRoot);
    }
  }

  @Test
  void syncsElfBinaryAtomicallySelfHealsAndTalksOverMountedCompanySocket() throws Exception {
    var nativeProp = System.getProperty("sail.it.nativeBinary");
    var isRealSailBinary = false;
    Path hostBinary;
    if (nativeProp != null && !nativeProp.isBlank() && Files.isExecutable(Path.of(nativeProp))) {
      hostBinary = Path.of(nativeProp);
      isRealSailBinary = true;
    } else if (SailPaths.findInstalledBinary().isPresent()) {
      hostBinary = SailPaths.findInstalledBinary().get();
      isRealSailBinary = true;
    } else {
      hostBinary = Path.of("/usr/bin/env");
    }

    assertFalse(
        ContainerSailBinary.isAvailable(shell, CONTAINER),
        "/usr/local/bin/sail should not exist before sync");

    assertEquals(
        ContainerBinarySync.Result.UPDATED,
        ContainerSailBinary.syncIfPresent(shell, shell, CONTAINER, hostBinary));
    assertTrue(ContainerSailBinary.isAvailable(shell, CONTAINER));
    assertEquals(
        ContainerBinarySync.Result.ALREADY_PRESENT,
        ContainerSailBinary.syncIfPresent(shell, shell, CONTAINER, hostBinary));

    var stat =
        exec(
            CONTAINER,
            List.of("stat", "-c", "%u:%g:%a", ContainerSailBinary.CONTAINER_BINARY_PATH));
    assertTrue(stat.ok(), stat.stderr());
    assertEquals("0:0:755", stat.stdout().strip());

    // Self-heal when binary is removed while stamp still exists.
    assertTrue(
        exec(CONTAINER, List.of("rm", "-f", ContainerSailBinary.CONTAINER_BINARY_PATH)).ok());
    assertFalse(ContainerSailBinary.isAvailable(shell, CONTAINER));
    assertEquals(
        ContainerBinarySync.Result.UPDATED,
        ContainerSailBinary.syncIfPresent(shell, shell, CONTAINER, hostBinary));
    assertTrue(ContainerSailBinary.isAvailable(shell, CONTAINER));

    // Stale-binary upgrade: replacing with a different ELF updates both binary and stamp.
    var altBinary = Path.of("/usr/bin/true");
    if (Files.isExecutable(altBinary) && !altBinary.toRealPath().equals(hostBinary.toRealPath())) {
      assertEquals(
          ContainerBinarySync.Result.UPDATED,
          ContainerSailBinary.syncIfPresent(shell, shell, CONTAINER, altBinary));
      assertEquals(
          ContainerBinarySync.Result.UPDATED,
          ContainerSailBinary.syncIfPresent(shell, shell, CONTAINER, hostBinary));
    }

    // Mount company socket and verify dev inside the container receives ok:true.
    var locksDir = shortRoot.resolve("locks");
    var sockRoot = shortRoot.resolve("co");
    var hostDir = CompanySocketMount.ensureAttached(shell, locksDir, sockRoot, CONTAINER);
    var sessionId = "sess-it-1";
    var hostSock = hostDir.resolve(CompanySocketMount.socketFileName(sessionId));
    var containerSock = CompanySocketMount.containerSocketPath(sessionId);

    var dbPath = shortRoot.resolve("sail.db");
    var clock = InstantSource.fixed(Instant.parse("2026-12-27T12:00:00Z"));
    try (var db = Sqlite.open(dbPath)) {
      new SchemaManager(db).migrate();
      var streamLog = new StreamLog(db, (event, audience) -> {});
      var stores = CompanyStores.open(db, streamLog, clock);
      var fde = new FdeStore(db).add("ada", "Ada", "ada@example.com", "admin");
      var channel =
          stores.channels().createChannel(fde.id(), "c-1", "stead", "claude-code").value();
      var thread =
          stores
              .threads()
              .createThread(
                  fde.id(),
                  channel.id(),
                  "t-1",
                  "IT thread",
                  "hello",
                  ThreadStore.Visibility.CHANNEL,
                  List.of(),
                  "claude-code")
              .value();
      var scope =
          new CompanyActionScope(
              thread.id(),
              channel.id(),
              fde.id(),
              sessionId,
              ApprovalPolicy.AUTO,
              0,
              CompanyActionScope.DEFAULT_MAX_CHILDREN_PER_RUN,
              Set.of(thread.id()),
              "claude-code",
              null,
              null,
              false);
      var actions = new SailCompanyActions(stores, scope);
      try (var socket = SailCompanySocket.startForContainer(hostSock, actions)) {
        ShellExec.Result call;
        if (isRealSailBinary) {
          call =
              shell.exec(
                  ContainerExec.asDevUser(
                      CONTAINER,
                      ContainerExec.DEV_WORKSPACE,
                      Map.of("SAIL_COMPANY_SOCKET", containerSock),
                      List.of(ContainerSailBinary.CONTAINER_BINARY_PATH, "company", "channels")));
        } else {
          call =
              shell.exec(
                  ContainerExec.asDevUser(
                      CONTAINER,
                      ContainerExec.DEV_WORKSPACE,
                      Map.of("SAIL_COMPANY_SOCKET", containerSock),
                      List.of(
                          "python3",
                          "-c",
                          "import os,socket; s=socket.socket(socket.AF_UNIX);"
                              + " s.connect(os.environ['SAIL_COMPANY_SOCKET']);"
                              + " s.sendall(b'{\"action\":\"channels\"}\\n');"
                              + " print(s.makefile().readline().strip())")));
        }
        assertTrue(
            call.ok(), "company socket call failed: " + call.stderr() + " / " + call.stdout());
        assertTrue(
            call.stdout().contains("\"ok\":true") || call.stdout().contains("\"ok\": true"),
            "expected ok:true JSON response, got: " + call.stdout());
      }
    }
  }
}
