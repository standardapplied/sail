/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;

/**
 * This box's operator handle, read from {@code host.yaml}. An unconfigured or unreadable {@code
 * host.yaml} yields {@code null}.
 */
public final class NodeIdentity {

  private NodeIdentity() {}

  /** This box's operator FDE handle, or null when unset. */
  public static String handle() {
    return handle(SailPaths.hostConfigPath());
  }

  static String handle(Path hostYaml) {
    if (!Files.exists(hostYaml)) {
      return null;
    }
    try {
      return HostYaml.fromMap(YamlUtil.parseFile(hostYaml)).handle();
    } catch (IOException e) {
      return null;
    }
  }
}
