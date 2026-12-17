/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.traces.TraceExporter;
import java.io.IOException;
import java.nio.file.Path;
import java.util.concurrent.Callable;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Model.CommandSpec;
import picocli.CommandLine.Option;
import picocli.CommandLine.Spec;

/** Cold RL-ready trace inspection and export commands. */
@Command(
    name = "traces",
    description = "Inspect and export cold RL-ready agent traces.",
    mixinStandardHelpOptions = true,
    subcommands = {TracesCommand.Export.class})
public final class TracesCommand implements Runnable {

  @Spec private CommandSpec spec;

  @Override
  public void run() {
    spec.commandLine().usage(spec.commandLine().getOut());
  }

  /** Exports opted-in, non-restricted traces from {@code ~/.sail/traces/}. */
  @Command(
      name = "export",
      description = "Export opted-in RL-eligible traces as JSONL.",
      mixinStandardHelpOptions = true)
  public static final class Export implements Callable<Integer> {

    private static final String FORMAT_RL_JSONL = "rl-jsonl";

    @Spec private CommandSpec spec;

    @Option(
        names = "--rl-eligible",
        description = "Export only opted-in, non-restricted RL-eligible traces.")
    boolean rlEligible;

    @Option(names = "--company", description = "Filter exported traces to one company id.")
    String companyId;

    @Option(
        names = "--format",
        defaultValue = FORMAT_RL_JSONL,
        description = "Export format (supported: rl-jsonl).")
    String format = FORMAT_RL_JSONL;

    @Option(names = "--traces-dir", description = "Override the traces directory.")
    Path tracesDir;

    @Option(names = "--out", description = "Write exported JSONL to a file instead of stdout.")
    Path outFile;

    @Override
    public Integer call() {
      var err = spec.commandLine().getErr();
      if (!rlEligible) {
        err.println(
            "Refusing to export unverified traces: pass --rl-eligible to export opted-in,"
                + " non-restricted traces.");
        return CommandLine.ExitCode.USAGE;
      }
      if (!FORMAT_RL_JSONL.equals(format)) {
        err.println(
            "Unsupported export format '"
                + format
                + "': only '"
                + FORMAT_RL_JSONL
                + "' is supported.");
        return CommandLine.ExitCode.USAGE;
      }
      var dir = tracesDir != null ? tracesDir : SailPaths.tracesDir();
      try {
        if (outFile != null) {
          TraceExporter.exportRlJsonl(dir, companyId, outFile);
        } else {
          TraceExporter.exportRlJsonl(dir, companyId, spec.commandLine().getOut());
        }
        return CommandLine.ExitCode.OK;
      } catch (IOException | RuntimeException e) {
        err.println("Failed to export traces: " + e.getMessage());
        return CommandLine.ExitCode.SOFTWARE;
      }
    }
  }
}
