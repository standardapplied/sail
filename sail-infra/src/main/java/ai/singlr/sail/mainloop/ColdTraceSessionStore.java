/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.Sqlite;
import com.standardapplied.helios.session.store.SessionConflictException;
import com.standardapplied.helios.session.store.SessionEntry;
import com.standardapplied.helios.session.store.SessionEntryJson;
import com.standardapplied.helios.session.store.SessionStore;
import com.standardapplied.helios.session.store.SessionStoreException;
import com.standardapplied.helios.session.store.StoredSession;
import java.io.BufferedWriter;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Cold RL-ready Trace and Helios {@link SessionStore} strictly separated from {@code sail.db}.
 * Stores compressed JSONL trajectories ({@code .jsonl.gz} via Java stdlib GZIP) and indexes run
 * metadata plus verifiable reward signals in a separate {@code traces.db} SQLite database.
 */
public final class ColdTraceSessionStore implements SessionStore, AutoCloseable {

  private static final DateTimeFormatter MONTH_FMT =
      DateTimeFormatter.ofPattern("yyyy-MM").withZone(ZoneOffset.UTC);

  public record TraceRecord(
      String traceId,
      String runId,
      String sessionId,
      String companyId,
      String threadId,
      String agentId,
      RuntimeKind runtimeKind,
      String model,
      String status,
      int tokensIn,
      int tokensOut,
      long costMicroUsd,
      Boolean humanApproved,
      boolean humanSteered,
      boolean zfsReverted,
      String taskOutcome,
      boolean cloaked,
      boolean rlEligible,
      String filePath,
      long uncompressedBytes,
      long compressedBytes,
      long latencyMs,
      Instant createdAt) {}

  public record Footprint(long uncompressedBytes, long compressedBytes) {
    public double ratio() {
      return compressedBytes <= 0 ? 1.0 : (double) uncompressedBytes / compressedBytes;
    }
  }

  private final Path rootDir;
  private final Sqlite tracesDb;
  private final InstantSource clock;
  private final Map<String, Object> sessionLocks = new ConcurrentHashMap<>();

  public ColdTraceSessionStore(Path rootDir, InstantSource clock) throws IOException {
    this.rootDir = Objects.requireNonNull(rootDir, "rootDir");
    this.clock = Objects.requireNonNull(clock, "clock");
    Files.createDirectories(rootDir);
    this.tracesDb = Sqlite.open(rootDir.resolve("traces.db"));
    initSchema();
  }

  private void initSchema() {
    tracesDb.transaction(
        () -> {
          tracesDb.execute(
              """
              CREATE TABLE IF NOT EXISTS session_files (
                  session_id TEXT PRIMARY KEY,
                  file_path TEXT NOT NULL,
                  entry_count INTEGER NOT NULL DEFAULT 0,
                  uncompressed_bytes INTEGER NOT NULL DEFAULT 0,
                  compressed_bytes INTEGER NOT NULL DEFAULT 0,
                  updated_at INTEGER NOT NULL
              )""");
          tracesDb.execute(
              """
              CREATE TABLE IF NOT EXISTS traces (
                  trace_id TEXT PRIMARY KEY,
                  run_id TEXT NOT NULL,
                  session_id TEXT NOT NULL,
                  company_id TEXT NOT NULL,
                  thread_id TEXT NOT NULL,
                  agent_id TEXT NOT NULL,
                  runtime_kind TEXT NOT NULL,
                  model TEXT NOT NULL,
                  status TEXT NOT NULL,
                  tokens_in INTEGER NOT NULL,
                  tokens_out INTEGER NOT NULL,
                  cost_micro_usd INTEGER NOT NULL,
                  human_approved INTEGER,
                  human_steered INTEGER NOT NULL DEFAULT 0,
                  zfs_reverted INTEGER NOT NULL DEFAULT 0,
                  task_outcome TEXT,
                  cloaked INTEGER NOT NULL DEFAULT 0,
                  rl_eligible INTEGER NOT NULL DEFAULT 0,
                  file_path TEXT NOT NULL,
                  uncompressed_bytes INTEGER NOT NULL DEFAULT 0,
                  compressed_bytes INTEGER NOT NULL DEFAULT 0,
                  latency_ms INTEGER NOT NULL DEFAULT 0,
                  created_at INTEGER NOT NULL
              )""");
          tracesDb.execute(
              "CREATE INDEX IF NOT EXISTS idx_traces_rl ON traces(rl_eligible, created_at)");
          tracesDb.execute(
              "CREATE INDEX IF NOT EXISTS idx_traces_thread ON traces(thread_id, created_at)");
        });
  }

  @Override
  public StoredSession load(String sessionId) {
    SessionStore.requireValidId(sessionId);
    synchronized (lockOf(sessionId)) {
      var filePath = sessionFilePath(sessionId);
      if (filePath.isEmpty() || !Files.exists(filePath.get())) {
        return StoredSession.fold(sessionId, 0L, List.of());
      }
      var entries = GzipJsonlFiles.readEntries(filePath.get());
      return StoredSession.fold(sessionId, entries.size(), entries);
    }
  }

  @Override
  public void append(String sessionId, long expectedSeq, List<SessionEntry> entries) {
    SessionStore.requireValidId(sessionId);
    Objects.requireNonNull(entries, "entries");
    if (entries.isEmpty()) {
      return;
    }
    synchronized (lockOf(sessionId)) {
      var existingMeta = readSessionMeta(sessionId);
      var currentCount = existingMeta == null ? 0L : existingMeta.entryCount();
      if (currentCount != expectedSeq) {
        throw new SessionConflictException(sessionId, expectedSeq, currentCount);
      }
      var target =
          existingMeta != null
              ? Path.of(existingMeta.filePath())
              : allocateFile("session_" + sessionId);
      var sb = new StringBuilder();
      for (var entry : entries) {
        sb.append(SessionEntryJson.write(entry)).append('\n');
      }
      var rawBytes = sb.toString().getBytes(StandardCharsets.UTF_8);
      GzipJsonlFiles.appendCompressed(target, rawBytes);
      var compressedSize = GzipJsonlFiles.sizeOf(target);
      var totalUncompressed =
          (existingMeta == null ? 0L : existingMeta.uncompressedBytes()) + rawBytes.length;
      var newCount = currentCount + entries.size();
      tracesDb.transaction(
          () ->
              tracesDb.execute(
                  """
                  INSERT INTO session_files
                      (session_id, file_path, entry_count, uncompressed_bytes, compressed_bytes, updated_at)
                  VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                  ON CONFLICT(session_id) DO UPDATE SET
                      entry_count = excluded.entry_count,
                      uncompressed_bytes = excluded.uncompressed_bytes,
                      compressed_bytes = excluded.compressed_bytes,
                      updated_at = excluded.updated_at""",
                  sessionId,
                  target.toString(),
                  newCount,
                  totalUncompressed,
                  compressedSize,
                  clock.instant()));
    }
  }

  /**
   * Appends structured trajectory lines for non-Helios (Subscription Harness) runs into {@code
   * .jsonl.gz}.
   */
  public Path appendTrajectory(String runId, List<Map<String, Object>> events) {
    var target = allocateFile("run_" + runId);
    var sb = new StringBuilder();
    for (var event : events) {
      sb.append(YamlUtil.dumpJson(event)).append('\n');
    }
    var rawBytes = sb.toString().getBytes(StandardCharsets.UTF_8);
    GzipJsonlFiles.appendCompressed(target, rawBytes);
    tracesDb.transaction(
        () ->
            tracesDb.execute(
                """
                INSERT INTO session_files
                    (session_id, file_path, entry_count, uncompressed_bytes, compressed_bytes, updated_at)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                ON CONFLICT(session_id) DO UPDATE SET
                    entry_count = session_files.entry_count + excluded.entry_count,
                    uncompressed_bytes = session_files.uncompressed_bytes + excluded.uncompressed_bytes,
                    compressed_bytes = excluded.compressed_bytes,
                    updated_at = excluded.updated_at""",
                runId,
                target.toString(),
                (long) events.size(),
                (long) rawBytes.length,
                GzipJsonlFiles.sizeOf(target),
                clock.instant()));
    return target;
  }

  public Footprint footprintOf(String sessionOrRunId) {
    var meta = readSessionMeta(sessionOrRunId);
    if (meta == null) {
      return new Footprint(0L, 0L);
    }
    return new Footprint(meta.uncompressedBytes(), meta.compressedBytes());
  }

  public Optional<Path> sessionFilePath(String sessionId) {
    var meta = readSessionMeta(sessionId);
    return meta == null ? Optional.empty() : Optional.of(Path.of(meta.filePath()));
  }

  public void recordTrace(TraceRecord record) {
    Objects.requireNonNull(record, "record");
    tracesDb.transaction(
        () ->
            tracesDb.execute(
                """
                INSERT OR REPLACE INTO traces (
                    trace_id, run_id, session_id, company_id, thread_id, agent_id, runtime_kind,
                    model, status, tokens_in, tokens_out, cost_micro_usd, human_approved,
                    human_steered, zfs_reverted, task_outcome, cloaked, rl_eligible, file_path,
                    uncompressed_bytes, compressed_bytes, latency_ms, created_at)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16,
                        ?17, ?18, ?19, ?20, ?21, ?22, ?23)""",
                record.traceId(),
                record.runId(),
                record.sessionId(),
                record.companyId(),
                record.threadId(),
                record.agentId(),
                record.runtimeKind().wire(),
                record.model(),
                record.status(),
                (long) record.tokensIn(),
                (long) record.tokensOut(),
                record.costMicroUsd(),
                record.humanApproved() == null ? null : (record.humanApproved() ? 1L : 0L),
                record.humanSteered() ? 1L : 0L,
                record.zfsReverted() ? 1L : 0L,
                record.taskOutcome(),
                record.cloaked() ? 1L : 0L,
                record.rlEligible() ? 1L : 0L,
                record.filePath(),
                record.uncompressedBytes(),
                record.compressedBytes(),
                record.latencyMs(),
                record.createdAt()));
  }

  /** Updates verifiable reward signals for a recorded trace. */
  public void recordReward(String traceId, Boolean humanApproved, String taskOutcome) {
    tracesDb.transaction(
        () ->
            tracesDb.execute(
                """
                UPDATE traces
                SET human_approved = COALESCE(?1, human_approved),
                    task_outcome = COALESCE(?2, task_outcome)
                WHERE trace_id = ?3""",
                humanApproved == null ? null : (humanApproved ? 1L : 0L),
                taskOutcome,
                traceId));
  }

  /** Explicitly toggles {@code rl_eligible} (defaults to {@code false} fail-closed). */
  public void setRlEligible(String traceId, boolean eligible) {
    tracesDb.transaction(
        () ->
            tracesDb.execute(
                "UPDATE traces SET rl_eligible = ?1 WHERE trace_id = ?2",
                eligible ? 1L : 0L,
                traceId));
  }

  public Optional<TraceRecord> findTrace(String traceId) {
    return tracesDb.read(
        () ->
            tracesDb.queryOne(
                """
                SELECT trace_id, run_id, session_id, company_id, thread_id, agent_id, runtime_kind,
                       model, status, tokens_in, tokens_out, cost_micro_usd, human_approved,
                       human_steered, zfs_reverted, task_outcome, cloaked, rl_eligible, file_path,
                       uncompressed_bytes, compressed_bytes, latency_ms, created_at
                FROM traces WHERE trace_id = ?1""",
                ColdTraceSessionStore::mapTrace,
                traceId));
  }

  public List<TraceRecord> allTraces() {
    return tracesDb.read(
        () ->
            tracesDb.query(
                """
                SELECT trace_id, run_id, session_id, company_id, thread_id, agent_id, runtime_kind,
                       model, status, tokens_in, tokens_out, cost_micro_usd, human_approved,
                       human_steered, zfs_reverted, task_outcome, cloaked, rl_eligible, file_path,
                       uncompressed_bytes, compressed_bytes, latency_ms, created_at
                FROM traces ORDER BY created_at ASC""",
                ColdTraceSessionStore::mapTrace));
  }

  /** Exports ONLY traces with {@code rl_eligible = 1} to a clean RL-ready JSONL file. */
  public int exportRlJsonl(Path outputFile) throws IOException {
    var eligible =
        tracesDb.read(
            () ->
                tracesDb.query(
                    """
                    SELECT trace_id, run_id, session_id, company_id, thread_id, agent_id,
                           runtime_kind, model, status, tokens_in, tokens_out, cost_micro_usd,
                           human_approved, human_steered, zfs_reverted, task_outcome, cloaked,
                           rl_eligible, file_path, uncompressed_bytes, compressed_bytes, latency_ms,
                           created_at
                    FROM traces WHERE rl_eligible = 1 ORDER BY created_at ASC""",
                    ColdTraceSessionStore::mapTrace));
    Files.createDirectories(outputFile.getParent());
    try (BufferedWriter writer = Files.newBufferedWriter(outputFile, StandardCharsets.UTF_8)) {
      for (var trace : eligible) {
        var row = new LinkedHashMap<String, Object>();
        row.put("trace_id", trace.traceId());
        row.put("run_id", trace.runId());
        row.put("company_id", trace.companyId());
        row.put("runtime_kind", trace.runtimeKind().wire());
        row.put("model", trace.model());
        row.put("status", trace.status());
        row.put("cloaked", trace.cloaked());
        row.put("human_approved", trace.humanApproved());
        row.put("task_outcome", trace.taskOutcome());
        row.put("tokens_in", trace.tokensIn());
        row.put("tokens_out", trace.tokensOut());
        row.put("cost_micro_usd", trace.costMicroUsd());
        row.put("trajectory_lines", GzipJsonlFiles.readLines(Path.of(trace.filePath())));
        writer.write(YamlUtil.dumpJson(row));
        writer.newLine();
      }
    }
    return eligible.size();
  }

  @Override
  public void close() {
    tracesDb.close();
  }

  private record SessionMeta(
      String filePath, long entryCount, long uncompressedBytes, long compressedBytes) {}

  private SessionMeta readSessionMeta(String sessionId) {
    return tracesDb.read(
        () ->
            tracesDb
                .queryOne(
                    "SELECT file_path, entry_count, uncompressed_bytes, compressed_bytes"
                        + " FROM session_files WHERE session_id = ?1",
                    row ->
                        new SessionMeta(
                            row.text(0), row.integer(1), row.integer(2), row.integer(3)),
                    sessionId)
                .orElse(null));
  }

  private Path allocateFile(String baseName) {
    var monthDir = rootDir.resolve(MONTH_FMT.format(clock.instant()));
    try {
      Files.createDirectories(monthDir);
    } catch (IOException e) {
      throw new SessionStoreException("Failed to create trace directory " + monthDir, e);
    }
    var safe = baseName.replaceAll("[^a-zA-Z0-9._-]", "_");
    return monthDir.resolve(safe + ".jsonl.gz");
  }

  private Object lockOf(String sessionId) {
    return sessionLocks.computeIfAbsent(sessionId, ignored -> new Object());
  }

  private static TraceRecord mapTrace(Sqlite.Row row) {
    var runtime = "harness".equals(row.text(6)) ? RuntimeKind.HARNESS : RuntimeKind.HELIOS;
    return new TraceRecord(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        row.text(4),
        row.text(5),
        runtime,
        row.text(7),
        row.text(8),
        (int) row.integer(9),
        (int) row.integer(10),
        row.integer(11),
        row.isNull(12) ? null : row.integer(12) != 0,
        row.integer(13) != 0,
        row.integer(14) != 0,
        row.text(15),
        row.integer(16) != 0,
        row.integer(17) != 0,
        row.text(18),
        row.integer(19),
        row.integer(20),
        row.integer(21),
        row.instant(22));
  }
}
