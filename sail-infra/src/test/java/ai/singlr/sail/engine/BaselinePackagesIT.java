/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import org.junit.jupiter.api.Test;

/**
 * Validates the baseline tool guarantee against a real Ubuntu 24.04 container: a freshly prepared
 * container exposes {@code gh} and {@code rg} to the dev user (the bake fails loudly if either apt
 * name stops resolving on the image).
 */
class BaselinePackagesIT extends AbstractIncusIT {

  private static final String CONTAINER = "sail-it-baseline";

  @Test
  void baselineToolsPresentFresh() throws Exception {
    ensureIncusOrSkip();
    try {
      launchPrepared(CONTAINER);
      var dev =
          exec(
              CONTAINER,
              List.of(
                  "bash",
                  "-c",
                  "userdel -r ubuntu 2>/dev/null || true;"
                      + " id -u dev >/dev/null 2>&1 || useradd -m -u 1000 -s /bin/bash dev"));
      assertTrue(dev.ok(), "the dev user must exist: " + dev.stderr());
      assertToolRuns("gh");
      assertToolRuns("rg");
    } finally {
      deleteContainerQuietly(CONTAINER);
    }
  }

  private void assertToolRuns(String binary) throws Exception {
    var result = shell.exec(ContainerExec.asDevUser(CONTAINER, List.of(binary, "--version")));
    assertTrue(result.ok(), binary + " --version must succeed as the dev user: " + result.stderr());
  }
}
