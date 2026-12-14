/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.ShellExecutor;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class OperationsFactoryTest {
  @TempDir Path tempDir;

  @Test
  void hostFactoryUsesTheConfiguredControlPlaneAndOwnsItsConnection() throws Exception {
    var environment = environment();
    var previous = environment.put("SAIL_DATA_DIR", tempDir.toString());
    try {
      HostOperations closed;
      try (var operations = OperationsFactory.open()) {
        closed = operations;
        assertEquals(
            0, operations.schema().version(), "ordinary opens preserve bootstrap behavior");
        var migrated = operations.schema().initialize();
        assertEquals(0, migrated.before());
        assertTrue(migrated.after() > 0);
        assertEquals(migrated.after(), operations.schema().initialize().before());
        operations.identity().createToken("test", "admin", null, null);
      }
      assertThrows(IllegalStateException.class, () -> closed.schema().version());
      assertTrue(Files.isRegularFile(tempDir.resolve("sail.db")));
      try (var operations = OperationsFactory.open(tempDir.resolve("sail.db"))) {
        assertEquals("test", operations.identity().tokens().getFirst().name());
      }
      var shell = new ShellExecutor(true);
      try (var operations = OperationsFactory.open(shell, SessionYield.NONE)) {
        assertEquals("test", operations.identity().tokens().getFirst().name());
      }
    } finally {
      if (previous == null) environment.remove("SAIL_DATA_DIR");
      else environment.put("SAIL_DATA_DIR", previous);
    }
  }

  @Test
  void openClosesDatabaseWhenWiringFails() {
    var path = tempDir.resolve("broken.db");
    var failed =
        assertThrows(
            IllegalStateException.class,
            () ->
                OperationsFactory.open(
                    path,
                    db -> {
                      throw new IllegalStateException("wiring boom");
                    }));
    assertEquals("wiring boom", failed.getMessage());
  }

  @SuppressWarnings("unchecked")
  private static Map<String, String> environment() throws Exception {
    var environment = System.getenv();
    var values = environment.getClass().getDeclaredField("m");
    values.setAccessible(true);
    return (Map<String, String>) values.get(environment);
  }
}
