/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.YamlUtil;
import java.nio.file.Files;
import java.nio.file.Path;

/**
 * This box's operator handle from {@code host.yaml}. A box with no {@code host.yaml} names no
 * operator; a file that exists but cannot be read fails loudly.
 */
public final class BoxIdentity {

  private BoxIdentity() {}

  public static String handle() {
    return handle(SailPaths.hostConfigPath());
  }

  static String handle(Path hostYaml) {
    if (!Files.exists(hostYaml)) {
      return null;
    }
    try {
      return HostYaml.fromMap(YamlUtil.parseFile(hostYaml)).handle();
    } catch (Exception e) {
      throw new IllegalStateException(
          "Box identity lives in "
              + hostYaml
              + ", which could not be read: "
              + e.getMessage()
              + ".",
          e);
    }
  }
}
