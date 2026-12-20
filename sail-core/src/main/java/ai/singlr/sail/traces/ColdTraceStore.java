/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.traces;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.PrivateDirectory;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.io.Writer;
import java.nio.file.Path;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Cold RL-ready trace store strictly isolated from {@code sail.db}. Writes compressed JSONL
 * trajectories under {@code <tracesDir>/YYYY-MM/run_<traceId>.jsonl.gz} inside a {@code 0700}
 * private directory and maintains an independent WAL-mode SQLite index at {@code
 * <tracesDir>/traces.db}.
 *
 * <p>RL eligibility is fail-closed: only finished runs where the company opted into RL collection
 * and the thread is not restricted are marked {@code rl_eligible = 1} and exported.
 */
public final class ColdTraceStore implements AutoCloseable {

  private static final DateTimeFormatter MONTH_FMT =
      DateTimeFormatter.ofPattern("yyyy-MM").withZone(ZoneOffset.UTC);
  private static final int LOCK_STRIPES = 64;

  private static final String SELECT_COLUMNS =
      "SELECT trace_id, run_id, company_id, thread_id, agent_id, runtime_kind, model, status,"
          + " tokens_in, tokens_out, cost_micro_usd, human_approved, human_steered, zfs_reverted,"
          + " task_outcome, cloaked, rl_eligible, file_path, created_at, billing_source"
          + " FROM traces";

  /** Inputs for opening a new cold trace run. */
  public record OpenRun(
      String traceId,
      String runId,
      String companyId,
      String threadId,
      String agentId,
      String runtimeKind,
      String model,
      boolean cloaked,
      boolean companyRlOptIn,
      boolean restrictedThread,
      String billingSource) {

    public OpenRun(
        String traceId,
        String runId,
        String companyId,
        String threadId,
        String agentId,
        String runtimeKind,
        String model,
        boolean cloaked,
        boolean companyRlOptIn,
        boolean restrictedThread) {
      this(
          traceId,
          runId,
          companyId,
          threadId,
          agentId,
          runtimeKind,
          model,
          cloaked,
          companyRlOptIn,
          restrictedThread,
          "helios".equals(runtimeKind) ? "api_key" : null);
    }
  }

  /** Verifiable reward signal updates; null components keep their stored value. */
  public record RewardUpdate(
      Boolean humanApproved, Boolean humanSteered, Boolean zfsReverted, String taskOutcome) {}

  /** Indexed metadata row from {@code traces.db}. */
  public record TraceRecord(
      String traceId,
      String runId,
      String companyId,
      String threadId,
      String agentId,
      String runtimeKind,
      String model,
      String status,
      long tokensIn,
      long tokensOut,
      long costMicroUsd,
      Boolean humanApproved,
      boolean humanSteered,
      boolean zfsReverted,
      String taskOutcome,
      boolean cloaked,
      boolean rlEligible,
      String filePath,
      Instant createdAt,
      String billingSource) {

    public TraceRecord(
        String traceId,
        String runId,
        String companyId,
        String threadId,
        String agentId,
        String runtimeKind,
        String model,
        String status,
        long tokensIn,
        long tokensOut,
        long costMicroUsd,
        Boolean humanApproved,
        boolean humanSteered,
        boolean zfsReverted,
        String taskOutcome,
        boolean cloaked,
        boolean rlEligible,
        String filePath,
        Instant createdAt) {
      this(
          traceId,
          runId,
          companyId,
          threadId,
          agentId,
          runtimeKind,
          model,
          status,
          tokensIn,
          tokensOut,
          costMicroUsd,
          humanApproved,
          humanSteered,
          zfsReverted,
          taskOutcome,
          cloaked,
          rlEligible,
          filePath,
          createdAt,
          null);
    }
  }

  private final Path tracesDir;
  private final Sqlite tracesDb;
  private final InstantSource clock;
  private final Object[] lockStripes = createStripes();

  public ColdTraceStore(Path tracesDir) {
    this(tracesDir, DateTimeUtils::now);
  }

  public ColdTraceStore(Path tracesDir, InstantSource clock) {
    var requested = Objects.requireNonNull(tracesDir, "tracesDir").toAbsolutePath().normalize();
    this.clock = Objects.requireNonNull(clock, "clock");
    this.tracesDir = TracePaths.ensureRoot(requested);
    var db = Sqlite.open(this.tracesDir.resolve("traces.db"));
    try {
      initSchema(db);
    } catch (RuntimeException e) {
      db.close();
      throw e;
    }
    this.tracesDb = db;
  }

  /**
   * Fail-closed RL eligibility: true only when the company explicitly opted in and the thread is
   * not restricted.
   */
  public static boolean computeRlEligible(boolean companyRlOptIn, boolean restrictedThread) {
    return companyRlOptIn && !restrictedThread;
  }

  /** Validates {@code traceId} against path traversal and unsafe filename characters. */
  public static String requireSafeTraceId(String traceId) {
    return TracePaths.requireSafeTraceId(traceId);
  }

  /** Opens and indexes a new cold trace run with status {@code running}. */
  public TraceRecord openRun(OpenRun run) {
    Objects.requireNonNull(run, "run");
    var traceId = TracePaths.requireSafeTraceId(run.traceId());
    var runId = Strings.requireNonBlank(run.runId(), "runId");
    var companyId = Strings.requireNonBlank(run.companyId(), "companyId");
    var threadId = Strings.requireNonBlank(run.threadId(), "threadId");
    var agentId = Strings.requireNonBlank(run.agentId(), "agentId");
    var runtimeKind = Strings.requireNonBlank(run.runtimeKind(), "runtimeKind");
    var model = Strings.requireNonBlank(run.model(), "model");
    var createdAt = clock.instant();
    var relativePath = MONTH_FMT.format(createdAt) + "/run_" + traceId + ".jsonl.gz";
    var resolved = TracePaths.resolveFile(tracesDir, relativePath);
    PrivateDirectory.ensure(resolved.getParent());
    var rlEligible = computeRlEligible(run.companyRlOptIn(), run.restrictedThread());
    var billingSource = Strings.isBlank(run.billingSource()) ? null : run.billingSource().trim();
    tracesDb.transaction(
        () ->
            tracesDb.execute(
                """
                INSERT INTO traces (
                    trace_id, run_id, company_id, thread_id, agent_id, runtime_kind, model,
                    status, tokens_in, tokens_out, cost_micro_usd, human_approved, human_steered,
                    zfs_reverted, task_outcome, cloaked, rl_eligible, file_path, created_at,
                    billing_source)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 'running', 0, 0, 0, NULL, 0, 0, NULL,
                        ?8, ?9, ?10, ?11, ?12)""",
                traceId,
                runId,
                companyId,
                threadId,
                agentId,
                runtimeKind,
                model,
                boolInt(run.cloaked()),
                boolInt(rlEligible),
                relativePath,
                createdAt,
                billingSource));
    return new TraceRecord(
        traceId,
        runId,
        companyId,
        threadId,
        agentId,
        runtimeKind,
        model,
        "running",
        0L,
        0L,
        0L,
        null,
        false,
        false,
        null,
        run.cloaked(),
        rlEligible,
        relativePath,
        createdAt,
        billingSource);
  }

  /** Appends one JSONL event line to the compressed trajectory file of {@code traceId}. */
  public void appendEvent(String traceId, String jsonLine) {
    TracePaths.requireSafeTraceId(traceId);
    synchronized (lockOf(traceId)) {
      var target = TracePaths.resolveFile(tracesDir, requireFilePath(traceId));
      PrivateDirectory.ensure(target.getParent());
      GzipJsonlFiles.appendLine(target, jsonLine);
    }
  }

  /** Updates verifiable reward signals for {@code traceId}; null fields stay unchanged. */
  public void recordReward(String traceId, RewardUpdate reward) {
    TracePaths.requireSafeTraceId(traceId);
    Objects.requireNonNull(reward, "reward");
    tracesDb.transaction(
        () -> {
          tracesDb.execute(
              """
              UPDATE traces
              SET human_approved = COALESCE(?1, human_approved),
                  human_steered = COALESCE(?2, human_steered),
                  zfs_reverted = COALESCE(?3, zfs_reverted),
                  task_outcome = COALESCE(?4, task_outcome)
              WHERE trace_id = ?5""",
              nullableBoolInt(reward.humanApproved()),
              nullableBoolInt(reward.humanSteered()),
              nullableBoolInt(reward.zfsReverted()),
              reward.taskOutcome(),
              traceId);
          if (tracesDb.changes() == 0) {
            throw new IllegalArgumentException("Unknown traceId: " + traceId);
          }
        });
  }

  /** Marks {@code traceId} finished with final status, token counts, and micro-USD cost. */
  public void finishRun(
      String traceId, String status, long tokensIn, long tokensOut, long costMicroUsd) {
    TracePaths.requireSafeTraceId(traceId);
    Strings.requireNonBlank(status, "status");
    if (tokensIn < 0 || tokensOut < 0 || costMicroUsd < 0) {
      throw new IllegalArgumentException("Token counts and cost must be non-negative");
    }
    tracesDb.transaction(
        () -> {
          tracesDb.execute(
              """
              UPDATE traces
              SET status = ?1, tokens_in = ?2, tokens_out = ?3, cost_micro_usd = ?4
              WHERE trace_id = ?5""",
              status,
              tokensIn,
              tokensOut,
              costMicroUsd,
              traceId);
          if (tracesDb.changes() == 0) {
            throw new IllegalArgumentException("Unknown traceId: " + traceId);
          }
        });
  }

  /** Reads all compressed trajectory JSONL lines recorded for {@code traceId}. */
  public List<String> readEvents(String traceId) {
    TracePaths.requireSafeTraceId(traceId);
    synchronized (lockOf(traceId)) {
      return GzipJsonlFiles.readLines(TracePaths.resolveFile(tracesDir, requireFilePath(traceId)));
    }
  }

  /** Looks up the indexed metadata for {@code traceId}. */
  public Optional<TraceRecord> find(String traceId) {
    TracePaths.requireSafeTraceId(traceId);
    return tracesDb.read(
        () ->
            tracesDb.queryOne(
                SELECT_COLUMNS + " WHERE trace_id = ?1", ColdTraceStore::mapRow, traceId));
  }

  /**
   * Lists recent trace metadata rows ordered newest-first, optionally filtered to {@code threadId}
   * and bounded to {@code 1..200}.
   */
  public List<TraceRecord> listRecent(String threadId, int limit) {
    var bounded = Math.max(1, Math.min(limit, 200));
    if (Strings.isBlank(threadId)) {
      return tracesDb.read(
          () ->
              tracesDb.query(
                  SELECT_COLUMNS + " ORDER BY created_at DESC, trace_id DESC LIMIT ?1",
                  ColdTraceStore::mapRow,
                  bounded));
    }
    var trimmed = threadId.trim();
    return tracesDb.read(
        () ->
            tracesDb.query(
                SELECT_COLUMNS
                    + " WHERE thread_id = ?1 ORDER BY created_at DESC, trace_id DESC LIMIT ?2",
                ColdTraceStore::mapRow,
                trimmed,
                bounded));
  }

  /**
   * Streams RL-ready JSONL records to {@code out} strictly for finished rows with {@code
   * rl_eligible = 1}, optionally scoped to {@code companyId}. In-flight {@code running} runs are
   * excluded so export never reads an active trajectory mid-run.
   */
  public int exportRlEligible(String companyId, Writer out) throws IOException {
    Objects.requireNonNull(out, "out");
    var eligible = queryEligible(companyId);
    var count = 0;
    for (var trace : eligible) {
      if (!trace.rlEligible() || "running".equals(trace.status())) {
        continue;
      }
      List<String> lines;
      synchronized (lockOf(trace.traceId())) {
        lines = GzipJsonlFiles.readLines(TracePaths.resolveFile(tracesDir, trace.filePath()));
      }
      out.write(TraceExporter.formatRecord(trace, lines));
      out.write('\n');
      count++;
    }
    out.flush();
    return count;
  }

  /** The canonical root traces directory holding {@code traces.db} and monthly subdirectories. */
  public Path tracesDir() {
    return tracesDir;
  }

  @Override
  public void close() {
    tracesDb.close();
  }

  private static void initSchema(Sqlite db) {
    db.transaction(
        () -> {
          db.execute(
              """
              CREATE TABLE IF NOT EXISTS traces (
                  trace_id TEXT PRIMARY KEY,
                  run_id TEXT NOT NULL,
                  company_id TEXT NOT NULL,
                  thread_id TEXT NOT NULL,
                  agent_id TEXT NOT NULL,
                  runtime_kind TEXT NOT NULL,
                  model TEXT NOT NULL,
                  status TEXT NOT NULL,
                  tokens_in INTEGER NOT NULL DEFAULT 0,
                  tokens_out INTEGER NOT NULL DEFAULT 0,
                  cost_micro_usd INTEGER NOT NULL DEFAULT 0,
                  human_approved INTEGER,
                  human_steered INTEGER NOT NULL DEFAULT 0,
                  zfs_reverted INTEGER NOT NULL DEFAULT 0,
                  task_outcome TEXT,
                  cloaked INTEGER NOT NULL DEFAULT 0,
                  rl_eligible INTEGER NOT NULL DEFAULT 0,
                  file_path TEXT NOT NULL,
                  created_at INTEGER NOT NULL,
                  billing_source TEXT
              )""");
          var hasBilling =
              db.query("PRAGMA table_info(traces)", row -> row.text(1)).contains("billing_source");
          if (!hasBilling) {
            db.execute("ALTER TABLE traces ADD COLUMN billing_source TEXT");
          }
          db.execute(
              """
              CREATE INDEX IF NOT EXISTS idx_traces_company_rl_created
                  ON traces(company_id, rl_eligible, created_at)""");
          db.execute(
              """
              CREATE INDEX IF NOT EXISTS idx_traces_thread_created
                  ON traces(thread_id, created_at DESC, trace_id DESC)""");
          db.execute(
              """
              CREATE INDEX IF NOT EXISTS idx_traces_created
                  ON traces(created_at DESC, trace_id DESC)""");
        });
  }

  private List<TraceRecord> queryEligible(String companyId) {
    if (Strings.isBlank(companyId)) {
      return tracesDb.read(
          () ->
              tracesDb.query(
                  SELECT_COLUMNS
                      + " WHERE rl_eligible = 1 AND status != 'running'"
                      + " ORDER BY created_at ASC, trace_id ASC",
                  ColdTraceStore::mapRow));
    }
    return tracesDb.read(
        () ->
            tracesDb.query(
                SELECT_COLUMNS
                    + " WHERE company_id = ?1 AND rl_eligible = 1 AND status != 'running'"
                    + " ORDER BY created_at ASC, trace_id ASC",
                ColdTraceStore::mapRow,
                companyId));
  }

  private String requireFilePath(String traceId) {
    return tracesDb
        .read(
            () ->
                tracesDb.queryOne(
                    "SELECT file_path FROM traces WHERE trace_id = ?1",
                    row -> row.text(0),
                    traceId))
        .orElseThrow(() -> new IllegalArgumentException("Unknown traceId: " + traceId));
  }

  private Object lockOf(String traceId) {
    return lockStripes[Math.floorMod(traceId.hashCode(), lockStripes.length)];
  }

  private static Object[] createStripes() {
    var stripes = new Object[LOCK_STRIPES];
    for (var i = 0; i < stripes.length; i++) {
      stripes[i] = new Object();
    }
    return stripes;
  }

  private static TraceRecord mapRow(Sqlite.Row row) {
    return new TraceRecord(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        row.text(4),
        row.text(5),
        row.text(6),
        row.text(7),
        row.integer(8),
        row.integer(9),
        row.integer(10),
        row.isNull(11) ? null : row.integer(11) != 0,
        row.integer(12) != 0,
        row.integer(13) != 0,
        row.text(14),
        row.integer(15) != 0,
        row.integer(16) != 0,
        row.text(17),
        row.instant(18),
        row.text(19));
  }

  private static long boolInt(boolean value) {
    return value ? 1L : 0L;
  }

  private static Long nullableBoolInt(Boolean value) {
    return value == null ? null : boolInt(value);
  }
}
