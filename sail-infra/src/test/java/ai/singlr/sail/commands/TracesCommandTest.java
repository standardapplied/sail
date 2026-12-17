/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.Sail;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.traces.ColdTraceStore;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;

class TracesCommandTest {

  private static final Instant FIXED = Instant.parse("2026-12-17T04:00:00Z");

  @TempDir Path dir;

  private record Ran(int exit, String stdout, String stderr) {}

  private static Ran run(String... args) {
    var out = new StringWriter();
    var err = new StringWriter();
    var cmd = new CommandLine(new Sail());
    cmd.setOut(new PrintWriter(out));
    cmd.setErr(new PrintWriter(err));
    var exit = cmd.execute(args);
    return new Ran(exit, out.toString(), err.toString());
  }

  private Path seedTraces() {
    var tracesDir = dir.resolve("traces");
    try (var store = new ColdTraceStore(tracesDir, () -> FIXED)) {
      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-1", "r1", "co-alpha", "th-1", "ag-1", "harness", "gpt-5", false, true, false));
      store.appendEvent("tr-1", "{\"kind\":\"assistant\",\"text\":\"shipped\"}");
      store.finishRun("tr-1", "completed", 500L, 120L, 900L);

      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-secret",
              "r2",
              "co-alpha",
              "th-restricted",
              "ag-1",
              "harness",
              "gpt-5",
              false,
              true,
              true));
      store.appendEvent("tr-secret", "{\"secret\":\"private-data\"}");
      store.finishRun("tr-secret", "completed", 10L, 10L, 10L);

      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-2", "r3", "co-beta", "th-2", "ag-2", "helios", "claude-5", true, true, false));
      store.appendEvent("tr-2", "{\"kind\":\"assistant\",\"text\":\"done\"}");
      store.finishRun("tr-2", "completed", 300L, 90L, 400L);
    }
    return tracesDir;
  }

  @Test
  void exportWritesOnlyRlEligibleTracesToStdoutAndSupportsCompanyAndFileOutput() throws Exception {
    var tracesDir = seedTraces();

    var all = run("traces", "export", "--rl-eligible", "--traces-dir", tracesDir.toString());
    assertEquals(0, all.exit(), all.stderr());
    assertFalse(all.stdout().contains("private-data"));
    assertFalse(all.stdout().contains("tr-secret"));
    assertEquals(2, all.stdout().lines().count());

    var outFile = dir.resolve("exports").resolve("rl.jsonl");
    var scoped =
        run(
            "traces",
            "export",
            "--rl-eligible",
            "--company",
            "co-beta",
            "--format",
            "rl-jsonl",
            "--traces-dir",
            tracesDir.toString(),
            "--out",
            outFile.toString());
    assertEquals(0, scoped.exit(), scoped.stderr());
    var written = Files.readAllLines(outFile);
    assertEquals(1, written.size());
    assertEquals("tr-2", YamlUtil.parseMap(written.getFirst()).get("trace_id"));
  }

  @Test
  void exportFailsClosedWithoutRlEligibleFlagOrWithUnsupportedFormat() {
    var tracesDir = seedTraces();

    var missingFlag = run("traces", "export", "--traces-dir", tracesDir.toString());
    assertEquals(CommandLine.ExitCode.USAGE, missingFlag.exit());
    assertTrue(missingFlag.stderr().contains("--rl-eligible"), missingFlag.stderr());
    assertEquals("", missingFlag.stdout());

    var badFormat =
        run(
            "traces",
            "export",
            "--rl-eligible",
            "--format",
            "csv",
            "--traces-dir",
            tracesDir.toString());
    assertEquals(CommandLine.ExitCode.USAGE, badFormat.exit());
    assertTrue(badFormat.stderr().contains("rl-jsonl"), badFormat.stderr());

    var help = run("traces");
    assertEquals(0, help.exit());
    assertTrue(help.stdout().contains("export"), help.stdout());
  }
}
