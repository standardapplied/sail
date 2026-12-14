/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.engine.AgentUnit;
import ai.singlr.sail.engine.Databases;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Edge-case coverage for {@link AgentStarts} and {@link ProcessEnd}. */
class AgentStartsAndProcessEndTest {

  private final Databases databases = new Databases();
  @TempDir Path tempDir;

  @AfterEach
  void tearDown() {
    databases.close();
  }

  @Test
  void loginWithNullFdeIdRefusesAsNoneStored() {
    var db = databases.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    var ex =
        assertThrows(
            ApiException.class,
            () ->
                AgentStarts.login(
                    new FdeStore(db), null, "ada", Harnesses.of("claude-code"), "acme-w"));
    assertEquals(ErrorCode.LOGIN_NOT_STORED, ex.failure().errorCode());
  }

  @Test
  void haltedReturnsFalseWhenShellFailsToAnswer() {
    ShellExec failing =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) throws IOException {
            throw new IOException("incus down");
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout)
              throws IOException {
            return exec(command);
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    assertFalse(
        ProcessEnd.halted(
            failing,
            "acme-w",
            AgentUnit.chat("00000000-0000-7000-8000-000000000001"),
            () -> {
              throw new IOException("gone failed");
            }));
  }
}
