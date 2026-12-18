/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.helios.HeliosSelfTest;
import java.util.concurrent.Callable;
import picocli.CommandLine.Command;

/**
 * Hidden native-image self-check verifying Helios 3.2.3 provider discovery, reversible {@code
 * Cloak} PII redaction, and {@code ColdTraceSessionStore} GZIP JSONL resumption inside a GraalVM
 * native binary.
 */
@Command(
    name = "_helios-selftest",
    hidden = true,
    description = "Verify Helios native-image provider discovery, Cloak, and session store.")
public final class HeliosSelfTestCommand implements Callable<Integer> {

  @Override
  public Integer call() {
    try {
      HeliosSelfTest.run(System.out);
      return 0;
    } catch (Exception failed) {
      System.err.println("helios-selftest failed: " + failed.getMessage());
      return 1;
    }
  }
}
