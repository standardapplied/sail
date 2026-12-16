/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;

/**
 * Runtime B — Subscription Harness ({@code claude-code} / {@code codex} / {@code antigravity}).
 * Launches the harness CLI inside the sandbox with ONLY {@code SAIL_COMPANY_SOCKET} and the
 * workspace directory (zero Sail API tokens or provider secrets on disk), speaking directly to the
 * host-side {@link SailCompanySocket} via {@code sail-company}.
 */
public final class HarnessAgentRuntime implements AgentRuntime {

  private final Function<RunRequest, List<String>> commandFactory;
  private final InstantSource clock;

  public HarnessAgentRuntime(
      Function<RunRequest, List<String>> commandFactory, InstantSource clock) {
    this.commandFactory = Objects.requireNonNull(commandFactory, "commandFactory");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  @Override
  public RuntimeKind kind() {
    return RuntimeKind.HARNESS;
  }

  @Override
  public RunResult execute(RunRequest request) {
    var startedAt = System.nanoTime();
    var traceId = "tr-" + Ids.newId();
    var cmd = commandFactory.apply(request);
    var trajectory = new ArrayList<Map<String, Object>>();
    trajectory.add(
        Map.of(
            "event", "harness_start",
            "harness", request.agent().modelOrHarness(),
            "thread_id", request.threadId(),
            "prompt", request.prompt()));

    String stdout;
    int exitCode;
    try {
      var pb = new ProcessBuilder(cmd);
      pb.directory(request.workspaceDir().toFile());
      pb.redirectErrorStream(true);
      var env = pb.environment();
      // Scoped Unix socket ONLY — never pass API keys or Sail admin tokens into the container.
      env.put("SAIL_COMPANY_SOCKET", request.companySocketPath().toAbsolutePath().toString());
      env.put("SAIL_THREAD_ID", request.threadId());
      env.put("SAIL_CHANNEL_ID", request.channelId());
      env.put("SAIL_SESSION_ID", request.sessionId());
      env.put("SAIL_PROMPT", request.prompt());
      env.put(
          "PATH",
          request.companyCliDir().toAbsolutePath()
              + ":"
              + env.getOrDefault("PATH", "/usr/bin:/bin"));

      var process = pb.start();
      stdout = new String(process.getInputStream().readAllBytes(), StandardCharsets.UTF_8).strip();
      var finished = process.waitFor(30, TimeUnit.SECONDS);
      if (!finished) {
        process.destroyForcibly();
        exitCode = 124;
      } else {
        exitCode = process.exitValue();
      }
    } catch (IOException | InterruptedException e) {
      if (e instanceof InterruptedException) {
        Thread.currentThread().interrupt();
      }
      stdout = "Harness execution error: " + e.getMessage();
      exitCode = 1;
    }

    var latencyMs = (System.nanoTime() - startedAt) / 1_000_000L;
    var pending = request.actions().pendingApproval();
    var status =
        pending != null
            ? Status.WAITING_APPROVAL
            : (exitCode == 0 ? Status.COMPLETED : Status.FAILED);

    var endEvent = new LinkedHashMap<String, Object>();
    endEvent.put("event", "harness_end");
    endEvent.put("exit_code", exitCode);
    endEvent.put("status", status.name().toLowerCase());
    endEvent.put("output", stdout);
    trajectory.add(endEvent);

    var traceFile = request.traceStore().appendTrajectory(request.runId(), trajectory);
    var footprint = request.traceStore().footprintOf(request.runId());

    request
        .traceStore()
        .recordTrace(
            new ColdTraceSessionStore.TraceRecord(
                traceId,
                request.runId(),
                request.sessionId(),
                request.companyId(),
                request.threadId(),
                request.agent().id(),
                RuntimeKind.HARNESS,
                request.agent().modelOrHarness(),
                status.name().toLowerCase(),
                0,
                0,
                0L,
                null,
                false,
                false,
                null,
                false,
                false,
                traceFile.toString(),
                footprint.uncompressedBytes(),
                footprint.compressedBytes(),
                latencyMs,
                clock.instant()));

    var spawnedIds =
        request.actions().spawnedChildren().stream()
            .map(SailCompanyActions.SpawnedChild::threadId)
            .toList();
    return new RunResult(
        request.runId(),
        request.sessionId(),
        traceId,
        status,
        stdout,
        pending == null ? null : pending.requestId(),
        pending == null ? null : pending.askSeq(),
        0,
        0,
        0L,
        latencyMs,
        false,
        spawnedIds);
  }
}
