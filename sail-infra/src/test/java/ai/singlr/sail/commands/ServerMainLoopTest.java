/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.MessagingRouter;
import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.api.SailApiServer;
import ai.singlr.sail.api.SessionYield;
import ai.singlr.sail.api.ThreadTurnsOnTheBox;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.nio.file.Path;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

final class ServerMainLoopTest {

  @TempDir Path tempDir;

  @Test
  void serverMainLoopOpensSweepsCreatesWakeWorkerAndClosesCleanly() throws Exception {
    try (var db = Sqlite.open(tempDir.resolve("sail.db"))) {
      new SchemaManager(db).migrate();
      var messaging = MessagingRouter.Stores.open(db);
      var automation = SailApiServer.Automation.open(messaging);
      var shell = new ScriptedShellExecutor();
      var locksDir = tempDir.resolve("locks");
      var coDir = tempDir.resolve("co");
      var tracesDir = tempDir.resolve("traces");
      var operations = OperationsFactory.create(db, shell, SessionYield.NONE);
      try (var mainLoop =
          ServerMainLoop.open(
              messaging,
              automation,
              shell,
              new ai.singlr.sail.engine.IncusDocumentBackend(shell),
              locksDir,
              coDir,
              tracesDir,
              (child, owner) -> {})) {
        assertNotNull(mainLoop.lifecycle());
        var resolved = mainLoop.companySocketResolver().apply("sess-abc");
        assertNotNull(resolved);
        assertTrue(resolved.startsWith("/var/lib/sail/co/s-"));

        try (var turns =
                ThreadTurnsOnTheBox.open(
                    messaging,
                    operations.chats(),
                    db,
                    new BoxInstances(shell),
                    operations.threadMachines(() -> false),
                    RunnerRegistry.defaultSinks(messaging.runners()::markOffline),
                    automation,
                    shell,
                    mainLoop.lifecycle(),
                    mainLoop.companySocketResolver());
            var worker = mainLoop.createWakeWorker(turns, "test-server")) {
          assertNotNull(worker);
          worker.start();
        } finally {
          operations.chats().close();
        }
      }
    }
  }
}
