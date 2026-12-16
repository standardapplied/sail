/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import com.standardapplied.helios.core.cloak.Cloak;
import com.standardapplied.helios.core.cloak.PatternDetector;
import com.standardapplied.helios.core.fault.Backoff;
import com.standardapplied.helios.core.fault.CircuitBreaker;
import com.standardapplied.helios.core.fault.FaultTolerance;
import com.standardapplied.helios.core.fault.RetryPolicy;
import com.standardapplied.helios.core.model.CancellationToken;
import com.standardapplied.helios.core.model.CloseableIterator;
import com.standardapplied.helios.core.model.Message;
import com.standardapplied.helios.core.model.MessageEncodings;
import com.standardapplied.helios.core.model.Model;
import com.standardapplied.helios.core.model.ModelChunk;
import com.standardapplied.helios.core.schema.OutputSchema;
import com.standardapplied.helios.core.tool.SessionContext;
import com.standardapplied.helios.core.tool.Tool;
import com.standardapplied.helios.session.AgentSession;
import com.standardapplied.helios.session.ResultMessage;
import com.standardapplied.helios.session.SessionOptions;
import com.standardapplied.helios.session.UserMessage;
import com.standardapplied.helios.session.execution.ExecutionProvider;
import com.standardapplied.helios.session.execution.ExecutionRequest;
import com.standardapplied.helios.session.execution.ExecutionResult;
import com.standardapplied.helios.session.execution.LocalProcessExecutionProvider;
import com.standardapplied.helios.session.execution.Runtime;
import com.standardapplied.helios.session.permissions.Permission;
import com.standardapplied.helios.session.permissions.PermissionMode;
import java.nio.file.Path;
import java.time.Duration;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Objects;
import java.util.Set;
import java.util.function.Function;

/**
 * Runtime A — Helios Native ({@code helios-session:3.2.2}). Runs {@link AgentSession} in-process on
 * the Sail host with FreeHand {@code Execute} talking to the scoped {@link SailCompanySocket},
 * opt-in {@link Cloak} PII redaction, {@link FaultTolerance} retry/circuit-breaker protection, and
 * crash-proof resumption via {@link ColdTraceSessionStore}.
 */
public final class HeliosAgentRuntime implements AgentRuntime {

  private final Function<RunRequest, Model> modelFactory;
  private final FaultTolerance faultTolerance;
  private final InstantSource clock;

  public HeliosAgentRuntime(Function<RunRequest, Model> modelFactory, InstantSource clock) {
    this.modelFactory = Objects.requireNonNull(modelFactory, "modelFactory");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.faultTolerance =
        FaultTolerance.newBuilder()
            .withRetry(
                RetryPolicy.newBuilder()
                    .withMaxAttempts(3)
                    .withBackoff(
                        Backoff.exponential(Duration.ofMillis(10), 2.0, Duration.ofMillis(100)))
                    .withJitter(0.1)
                    .withRetryOn(ex -> ex instanceof IllegalStateException)
                    .build())
            .withCircuitBreaker(
                CircuitBreaker.newBuilder()
                    .withFailureThreshold(5)
                    .withSuccessThreshold(1)
                    .withHalfOpenAfter(Duration.ofSeconds(5))
                    .withClock(clock)
                    .build())
            .build();
  }

  @Override
  public RuntimeKind kind() {
    return RuntimeKind.HELIOS;
  }

  @Override
  public RunResult execute(RunRequest request) {
    var startedAt = System.nanoTime();
    var traceId = "tr-" + Ids.newId();
    var cloakEnabled =
        ThreadHierarchy.effectiveCloak(
            request.companyPolicy().cloakDefault(),
            request.agent().cloakMode(),
            request.threadCloakOverride());
    var rawModel = modelFactory.apply(request);
    var protectedModel = new FaultTolerantModel(rawModel, faultTolerance);

    var pathEnv =
        request.companyCliDir().toAbsolutePath()
            + ":"
            + System.getenv().getOrDefault("PATH", "/usr/bin:/bin");
    try (var localExec =
        LocalProcessExecutionProvider.newBuilder()
            .withRuntime(Runtime.BASH, LocalProcessExecutionProvider.RuntimeHandler.dashC("bash"))
            .withRuntime(
                Runtime.PYTHON, LocalProcessExecutionProvider.RuntimeHandler.dashC("python3"))
            .withPath(pathEnv)
            .withShutdownHook(false)
            .build()) {
      var scopedExec =
          new ScopedExecutionProvider(
              localExec, request.workspaceDir(), request.companySocketPath());

      var optionsBuilder =
          SessionOptions.newBuilder()
              .withModel(protectedModel)
              .withSessionId(request.sessionId())
              .withClock(clock)
              .withAgentName(request.agent().slug())
              .withSystemPrompt(
                  request.agent().instructionsMd() + "\n\n" + SailCompanySocket.SKILL_MD)
              .withDynamicSystemPrompt(
                  "Current thread: " + request.threadId() + " | channel: " + request.channelId())
              .withExecutionProvider(scopedExec)
              .withPermission(Permission.empty(PermissionMode.BYPASS_PERMISSIONS))
              .withStore(request.traceStore());

      if (cloakEnabled) {
        optionsBuilder.withCloak(
            Cloak.newBuilder().withDetector(PatternDetector.standard()).build());
      }

      ResultMessage outcome;
      try (var session = AgentSession.open(optionsBuilder.build())) {
        outcome = session.runBlocking(UserMessage.text(request.prompt()));
      }

      var latencyMs = (System.nanoTime() - startedAt) / 1_000_000L;
      var pending = request.actions().pendingApproval();
      var finalText = outcome instanceof ResultMessage.Success s ? s.result() : outcome.toString();
      var status =
          pending != null
              ? Status.WAITING_APPROVAL
              : (outcome instanceof ResultMessage.Success ? Status.COMPLETED : Status.FAILED);
      var tokensIn = outcome.usage() == null ? 0 : outcome.usage().inputTokens();
      var tokensOut = outcome.usage() == null ? 0 : outcome.usage().outputTokens();
      var costMicroUsd = outcome.cost() == null ? 0L : outcome.cost().microUsd();
      var footprint = request.traceStore().footprintOf(request.sessionId());
      var filePath =
          request.traceStore().sessionFilePath(request.sessionId()).map(Path::toString).orElse("");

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
                  RuntimeKind.HELIOS,
                  request.agent().modelOrHarness(),
                  status.name().toLowerCase(),
                  tokensIn,
                  tokensOut,
                  costMicroUsd,
                  null,
                  false,
                  false,
                  null,
                  cloakEnabled,
                  false,
                  filePath,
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
          finalText,
          pending == null ? null : pending.requestId(),
          pending == null ? null : pending.askSeq(),
          tokensIn,
          tokensOut,
          costMicroUsd,
          latencyMs,
          cloakEnabled,
          spawnedIds);
    }
  }

  /** Injects default workspace workingDirectory and scoped socket env without exposing secrets. */
  private static final class ScopedExecutionProvider implements ExecutionProvider {
    private final ExecutionProvider delegate;
    private final Path workspaceDir;
    private final Path socketPath;

    ScopedExecutionProvider(ExecutionProvider delegate, Path workspaceDir, Path socketPath) {
      this.delegate = delegate;
      this.workspaceDir = workspaceDir;
      this.socketPath = socketPath;
    }

    @Override
    public Set<Runtime> supportedRuntimes() {
      return delegate.supportedRuntimes();
    }

    @Override
    public ExecutionResult execute(
        SessionContext session, ExecutionRequest request, CancellationToken cancellation) {
      var env = new LinkedHashMap<String, String>(request.environment());
      env.put("SAIL_COMPANY_SOCKET", socketPath.toAbsolutePath().toString());
      var builder =
          ExecutionRequest.newBuilder()
              .withRuntime(request.runtime())
              .withScript(request.script())
              .withArgs(request.args())
              .withWorkingDirectory(
                  request.workingDirectory() != null ? request.workingDirectory() : workspaceDir)
              .withTimeout(request.timeout())
              .withEnvironment(env);
      request.stdin().ifPresent(builder::withStdin);
      return delegate.execute(session, builder.build(), cancellation);
    }
  }

  /** Wraps model stream startup with Helios {@link FaultTolerance} (retry + circuit breaker). */
  private static final class FaultTolerantModel implements Model {
    private final Model delegate;
    private final FaultTolerance faultTolerance;

    FaultTolerantModel(Model delegate, FaultTolerance faultTolerance) {
      this.delegate = delegate;
      this.faultTolerance = faultTolerance;
    }

    @Override
    public CloseableIterator<ModelChunk> chatStream(List<Message> messages, List<Tool> tools) {
      return invoke(() -> delegate.chatStream(messages, tools));
    }

    @Override
    public CloseableIterator<ModelChunk> chatStream(
        List<Message> messages, List<Tool> tools, MessageEncodings encodings) {
      return invoke(() -> delegate.chatStream(messages, tools, encodings));
    }

    @Override
    public CloseableIterator<ModelChunk> chatStream(
        List<Message> messages, List<Tool> tools, OutputSchema<?> schema) {
      return invoke(() -> delegate.chatStream(messages, tools, schema));
    }

    @Override
    public CloseableIterator<ModelChunk> chatStream(
        List<Message> messages,
        List<Tool> tools,
        OutputSchema<?> schema,
        MessageEncodings encodings) {
      return invoke(() -> delegate.chatStream(messages, tools, schema, encodings));
    }

    @Override
    public String id() {
      return delegate.id();
    }

    @Override
    public String provider() {
      return delegate.provider();
    }

    @Override
    public int contextWindow() {
      return delegate.contextWindow();
    }

    @Override
    public int maxOutputTokens() {
      return delegate.maxOutputTokens();
    }

    @Override
    public void close() {
      delegate.close();
    }

    private CloseableIterator<ModelChunk> invoke(
        java.util.concurrent.Callable<CloseableIterator<ModelChunk>> call) {
      try {
        return faultTolerance.execute(call);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        throw new IllegalStateException("Interrupted while calling model", e);
      } catch (RuntimeException e) {
        throw e;
      } catch (Exception e) {
        throw new IllegalStateException("Model call failed after fault tolerance", e);
      }
    }
  }
}
