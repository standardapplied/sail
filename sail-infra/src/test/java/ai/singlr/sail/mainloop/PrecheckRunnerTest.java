/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.ClosesWhatItOpens;
import java.time.Duration;
import java.util.List;
import org.junit.jupiter.api.Test;

/** Unit tests for zero-token bounded {@link PrecheckRunner} execution and FD hygiene. */
class PrecheckRunnerTest {

  @Test
  void exitZeroWakesAndNonZeroSkipsWithStderrCapture() throws Exception {
    var before = ClosesWhatItOpens.baseline();
    var runner = PrecheckRunner.local();

    var wake = runner.run("printf 'new-events-found'");
    assertTrue(wake.shouldWake());
    assertEquals(0, wake.exitCode());
    assertEquals("new-events-found", wake.summary());

    var skip = runner.run("echo 'queue empty' >&2; exit 1");
    assertFalse(skip.shouldWake());
    assertEquals(1, skip.exitCode());
    assertEquals("queue empty", skip.summary());

    // Bounded capture drains >64 KiB on BOTH stdout and stderr simultaneously without pipe deadlock
    var bounded = PrecheckRunner.local(Duration.ofSeconds(5), 128);
    var noisy =
        bounded.run(
            "head -c 98304 /dev/zero | tr '\\0' 'a';"
                + " head -c 98304 /dev/zero | tr '\\0' 'b' >&2; exit 2");
    assertFalse(noisy.shouldWake());
    assertEquals(2, noisy.exitCode());
    assertEquals(128, noisy.summary().length());
    assertEquals("b".repeat(128), noisy.summary());

    // Custom command builder prefix (e.g. container exec) works cleanly
    var prefixed =
        PrecheckRunner.withCommandBuilder(
            cmd -> List.of("sh", "-c", "printf 'prefixed:'; " + cmd),
            Duration.ofSeconds(5),
            PrecheckRunner.DEFAULT_MAX_OUTPUT_BYTES);
    var custom = prefixed.run("printf 'ok'");
    assertTrue(custom.shouldWake());
    assertEquals("prefixed:ok", custom.summary());

    ClosesWhatItOpens.assertClosed("PrecheckRunner local and bounded runs", before);
  }

  @Test
  void timeoutKillsProcessTreeAndLeaksZeroFileDescriptors() throws Exception {
    var before = ClosesWhatItOpens.baseline();
    var runner = PrecheckRunner.local(Duration.ofMillis(150), 256);

    var outcome = runner.run("sleep 30 & wait");
    assertFalse(outcome.shouldWake());
    assertEquals(PrecheckRunner.TIMEOUT_EXIT_CODE, outcome.exitCode());
    assertTrue(outcome.summary().contains("timed out"), outcome.summary());

    ClosesWhatItOpens.assertClosed("PrecheckRunner timeout kill tree", before);
  }
}
