/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.engine.GracefulShutdown;
import ai.singlr.sail.store.Sqlite;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Server start: the server's operations are registered with its shutdown hook. */
class ServerStartCommandTest {

  @Test
  void theServersOperationsAreClosedAtItsShutdown(@TempDir Path dir) throws Exception {
    var shutdown = new GracefulShutdown();
    var said = new ByteArrayOutputStream();
    var out = System.out;
    try (var db = Sqlite.open(dir.resolve("sail.db"))) {
      ServerStartCommand.operations(db, shutdown);
      System.setOut(new PrintStream(said, true, StandardCharsets.UTF_8));
      try {
        shutdown.shutdown();
      } finally {
        System.setOut(out);
      }
    }

    assertEquals(
        "[shutdown] closed 1 resource(s) cleanly", said.toString(StandardCharsets.UTF_8).strip());
  }
}
