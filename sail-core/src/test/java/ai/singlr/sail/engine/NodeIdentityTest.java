/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** NodeIdentity reads the operator handle from {@code host.yaml}, tolerating absent files. */
class NodeIdentityTest {

  @Test
  void readsTopLevelAndLegacySyncHandles(@TempDir Path dir) throws IOException {
    var hostYaml = dir.resolve("host.yaml");
    assertNull(NodeIdentity.handle(hostYaml));

    Files.writeString(hostYaml, "handle: uday\n");
    assertEquals("uday", NodeIdentity.handle(hostYaml));

    Files.writeString(hostYaml, "sync:\n  role: main\n  handle: eng\n");
    assertEquals("eng", NodeIdentity.handle(hostYaml));
  }
}
