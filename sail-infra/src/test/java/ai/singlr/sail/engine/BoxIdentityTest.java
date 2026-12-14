/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.file.Files;
import java.nio.file.Path;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class BoxIdentityTest {

  @Test
  void aPersistedHandleIsReadAndAMissingHostConfigReturnsNull(@TempDir Path dir) throws Exception {
    var persisted = dir.resolve("persisted.yaml");
    Files.writeString(persisted, "handle: ada\n");
    assertEquals("ada", BoxIdentity.handle(persisted));

    var legacy = dir.resolve("legacy.yaml");
    Files.writeString(legacy, "sync:\n  handle: bob\n");
    assertEquals("bob", BoxIdentity.handle(legacy));

    assertNull(BoxIdentity.handle(dir.resolve("absent.yaml")));
  }

  @Test
  void aHostConfigThatExistsButCannotBeReadFailsLoud(@TempDir Path dir) throws Exception {
    var unreadable = Files.createDirectory(dir.resolve("host.yaml"));
    var failure = assertThrows(IllegalStateException.class, () -> BoxIdentity.handle(unreadable));
    assertTrue(failure.getMessage().contains(unreadable.toString()), failure.getMessage());
  }
}
