/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.traces;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import java.io.BufferedWriter;
import java.io.IOException;
import java.io.Writer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Objects;

/** High-level export seam and RL-JSONL formatter over {@link ColdTraceStore}. */
public final class TraceExporter {

  private static final int MAX_EVENT_CHARS = 1 << 20;

  private TraceExporter() {}

  /**
   * Exports finished RL-eligible traces from {@code tracesDir} into {@code out}. Returns {@code 0}
   * without creating {@code tracesDir} or {@code traces.db} if neither exists yet.
   */
  public static int exportRlJsonl(Path tracesDir, String companyId, Writer out) throws IOException {
    Objects.requireNonNull(tracesDir, "tracesDir");
    Objects.requireNonNull(out, "out");
    if (!Files.isDirectory(tracesDir, LinkOption.NOFOLLOW_LINKS)
        || !Files.isRegularFile(tracesDir.resolve("traces.db"), LinkOption.NOFOLLOW_LINKS)) {
      return 0;
    }
    try (var store = new ColdTraceStore(tracesDir)) {
      return store.exportRlEligible(companyId, out);
    }
  }

  /**
   * Exports finished RL-eligible traces from {@code tracesDir} into {@code outFile} via a sibling
   * temporary file and atomic replace so an existing output file is never truncated on error.
   */
  public static int exportRlJsonl(Path tracesDir, String companyId, Path outFile)
      throws IOException {
    Objects.requireNonNull(outFile, "outFile");
    var target = outFile.toAbsolutePath().normalize();
    var parent = target.getParent();
    if (parent != null) {
      Files.createDirectories(parent);
    }
    var temp = target.resolveSibling("." + target.getFileName() + "." + Ids.newId() + ".tmp");
    try {
      int count;
      try (BufferedWriter writer =
          Files.newBufferedWriter(temp, StandardCharsets.UTF_8, StandardOpenOption.CREATE_NEW)) {
        count = exportRlJsonl(tracesDir, companyId, writer);
      }
      Files.move(temp, target, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
      return count;
    } finally {
      Files.deleteIfExists(temp);
    }
  }

  static String formatRecord(ColdTraceStore.TraceRecord trace, List<String> lines) {
    var row = new LinkedHashMap<String, Object>();
    row.put("trace_id", trace.traceId());
    row.put("run_id", trace.runId());
    row.put("company_id", trace.companyId());
    row.put("thread_id", trace.threadId());
    row.put("agent_id", trace.agentId());
    row.put("runtime_kind", trace.runtimeKind());
    row.put("model", trace.model());
    row.put("status", trace.status());
    row.put("tokens_in", trace.tokensIn());
    row.put("tokens_out", trace.tokensOut());
    row.put("cost_micro_usd", trace.costMicroUsd());
    row.put("human_approved", trace.humanApproved());
    row.put("human_steered", trace.humanSteered());
    row.put("zfs_reverted", trace.zfsReverted());
    row.put("task_outcome", trace.taskOutcome());
    row.put("cloaked", trace.cloaked());
    row.put("rl_eligible", trace.rlEligible());
    row.put("created_at", DateTimeUtils.format(trace.createdAt()));
    row.put("events", parseEvents(lines));
    return YamlUtil.dumpJson(row);
  }

  private static List<Object> parseEvents(List<String> lines) {
    var parsed = new ArrayList<Object>(lines.size());
    for (var line : lines) {
      if (line.isBlank()) {
        continue;
      }
      if (line.charAt(0) == '{') {
        try {
          parsed.add(YamlUtil.parseJsonLine(line, MAX_EVENT_CHARS));
          continue;
        } catch (IllegalArgumentException unparseable) {
          parsed.add(line);
          continue;
        }
      }
      parsed.add(line);
    }
    return parsed;
  }
}
