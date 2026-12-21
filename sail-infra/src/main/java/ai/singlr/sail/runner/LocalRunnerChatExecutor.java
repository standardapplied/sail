/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.RunnerStore;
import java.io.BufferedWriter;
import java.io.IOException;
import java.io.Reader;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.Supplier;

/**
 * Worker-side {@link RunnerChatExecutor} managing strictly scoped chat sessions, runner credential
 * scrubbing, subscription billing-trap scrubbing ({@link SubscriptionEnv}), and deterministic
 * child-process reaping.
 */
public final class LocalRunnerChatExecutor implements RunnerChatExecutor {

  private static final int DEFAULT_PAGE_LIMIT = 200;
  private static final int MAX_PAGE_LIMIT = 1000;

  /** Seam for launching a harness process so tests run full round-trips deterministically. */
  @FunctionalInterface
  public interface ProcessLauncher {
    RunningProcess start(LaunchSpec spec) throws IOException;
  }

  /** Validated launch specification passed to {@link ProcessLauncher}. */
  public record LaunchSpec(
      String project,
      String workspace,
      Path workDir,
      Harness harness,
      List<String> argv,
      Map<String, String> env,
      boolean subscriptionMode) {

    public LaunchSpec {
      Objects.requireNonNull(project, "project");
      Objects.requireNonNull(workspace, "workspace");
      Objects.requireNonNull(harness, "harness");
      argv = List.copyOf(argv);
      env = Map.copyOf(env);
    }
  }

  /** Live child process pipes and lifecycle handle; {@link #close()} reaps process and pipes. */
  public interface RunningProcess extends AutoCloseable {
    Reader stdout();

    BufferedWriter stdin();

    boolean isAlive();

    @Override
    void close();
  }

  private final ProcessLauncher launcher;
  private final BiFunction<String, String, Optional<Path>> workspaceResolver;
  private final Supplier<Map<String, String>> baseEnvSupplier;
  private final Map<String, RunnerChatSession> sessions = new ConcurrentHashMap<>();
  private final AtomicReference<Consumer<Map<String, Object>>> eventSink =
      new AtomicReference<>(event -> {});
  private final AtomicBoolean closed = new AtomicBoolean(false);

  public LocalRunnerChatExecutor(
      RunnerStore.Kind kind, BiFunction<String, String, Optional<Path>> workspaceResolver) {
    this(defaultLauncher(kind), workspaceResolver, System::getenv);
  }

  public LocalRunnerChatExecutor(
      ProcessLauncher launcher, BiFunction<String, String, Optional<Path>> workspaceResolver) {
    this(launcher, workspaceResolver, System::getenv);
  }

  LocalRunnerChatExecutor(
      ProcessLauncher launcher,
      BiFunction<String, String, Optional<Path>> workspaceResolver,
      Supplier<Map<String, String>> baseEnvSupplier) {
    this.launcher = Objects.requireNonNull(launcher, "launcher");
    this.workspaceResolver = Objects.requireNonNull(workspaceResolver, "workspaceResolver");
    this.baseEnvSupplier = Objects.requireNonNull(baseEnvSupplier, "baseEnvSupplier");
  }

  public static ProcessLauncher defaultLauncher(RunnerStore.Kind kind) {
    return RunnerProcessLauncher.of(kind);
  }

  static List<String> incusExecCommand(LaunchSpec spec) {
    return RunnerProcessLauncher.incusExecCommand(spec);
  }

  @Override
  public void setEventSink(Consumer<Map<String, Object>> sink) {
    eventSink.set(sink == null ? event -> {} : sink);
  }

  @Override
  @SuppressWarnings("unchecked")
  public Map<String, Object> open(Map<String, Object> params) {
    requireOpen();
    var project = RunnerTurnParams.stringParam(params, "project");
    var workspace = RunnerTurnParams.stringParam(params, "workspace");
    NameValidator.requireValidProjectName(project);
    NameValidator.requireValidWorkspaceName(workspace);

    var harnessName =
        RunnerTurnParams.stringParamOrDefault(params, "harness", Harnesses.DEFAULT.yamlName());
    var harness = Harnesses.of(harnessName);
    var chat =
        harness
            .chat()
            .orElseThrow(
                () ->
                    new IllegalArgumentException(
                        "Harness '" + harnessName + "' does not support chat sessions."));
    var mode =
        RunnerTurnParams.stringParamOrDefault(params, "mode", chat.modes().getFirst().name());
    Harness.Mode.named(chat.modes(), mode, harness.displayName());
    var model =
        RunnerTurnParams.validatedModel(RunnerTurnParams.stringParamOrNull(params, "model"));
    var stored = Boolean.TRUE.equals(params.get("stored"));
    var loginEnv =
        stored
            ? RunnerTurnParams.validatedLoginEnv(params.get("login_env"), harness)
            : Map.<String, String>of();
    var companySocket = Boolean.TRUE.equals(params.get("company_socket"));
    var sessionId = Ids.newId().toString();
    var session =
        new RunnerChatSession(
            sessionId,
            RunnerTurnParams.stringParamOrNull(params, "thread_id"),
            project,
            workspace,
            harness,
            chat,
            mode,
            model,
            stored,
            (proj, ws, h, launch) ->
                startSessionProcess(sessionId, proj, ws, h, launch, loginEnv, companySocket),
            event -> eventSink.get().accept(event));
    sessions.put(sessionId, session);
    if (closed.get()) {
      sessions.remove(sessionId, session);
      session.shutdown();
      throw new IllegalStateException("Runner chat executor is closed.");
    }
    return Map.of("session", sessionId);
  }

  @Override
  public Map<String, Object> say(Map<String, Object> params) throws IOException {
    var session = requireSession(params);
    var text =
        Strings.requireNonBlank(RunnerTurnParams.stringParam(params, "text"), "Message text");
    var seq = session.sendMessage(text, RunnerTurnParams.stringParamOrNull(params, "client_id"));
    return Map.of("ok", true, "seq", seq);
  }

  @Override
  public Map<String, Object> answer(Map<String, Object> params) throws IOException {
    var session = requireSession(params);
    var requestId =
        Strings.requireNonBlank(RunnerTurnParams.stringParam(params, "request_id"), "request_id");
    session.answerRequest(requestId, RunnerReplyParser.parse(params.get("reply")));
    return Map.of("ok", true);
  }

  @Override
  public Map<String, Object> stop(Map<String, Object> params) {
    return Map.of("stopping", requireSession(params).stopTurn());
  }

  @Override
  public Map<String, Object> finish(Map<String, Object> params) {
    var session = requireSession(params);
    sessions.remove(session.id, session);
    session.shutdown();
    return Map.of("ok", true);
  }

  @Override
  public Map<String, Object> items(Map<String, Object> params) {
    var session = requireSession(params);
    var from = RunnerTurnParams.longParam(params, "from", 1L);
    var to = RunnerTurnParams.longParam(params, "to", Long.MAX_VALUE);
    var after = RunnerTurnParams.longParam(params, "after", 0L);
    var limit =
        (int)
            Math.clamp(
                RunnerTurnParams.longParam(params, "limit", DEFAULT_PAGE_LIMIT),
                1L,
                MAX_PAGE_LIMIT);
    return session.readItems(from, to, after, limit);
  }

  @Override
  public Map<String, Object> sent(Map<String, Object> params) {
    var session = requireSession(params);
    var clientId = RunnerTurnParams.stringParam(params, "client_id");
    return Map.of("sent", Strings.isNotBlank(clientId) && session.wasSent(clientId));
  }

  @Override
  public Map<String, Object> idle(Map<String, Object> params) {
    return Map.of("idle", requireSession(params).isIdle());
  }

  @Override
  public void close() {
    if (!closed.compareAndSet(false, true)) {
      return;
    }
    for (var id : List.copyOf(sessions.keySet())) {
      var removed = sessions.remove(id);
      if (removed != null) {
        removed.shutdown();
      }
    }
  }

  private final AtomicReference<java.util.function.Function<String, String>>
      companySocketPathProvider = new AtomicReference<>(ignored -> null);
  private final AtomicReference<java.util.function.BiFunction<String, String, String>>
      mcpConfigProvider = new AtomicReference<>((project, workspace) -> null);

  public void setCompanySocketPathProvider(java.util.function.Function<String, String> provider) {
    companySocketPathProvider.set(provider == null ? ignored -> null : provider);
  }

  public void setMcpConfigProvider(java.util.function.BiFunction<String, String, String> provider) {
    mcpConfigProvider.set(provider == null ? (p, w) -> null : provider);
  }

  private RunningProcess startSessionProcess(
      String sessionId,
      String project,
      String workspace,
      Harness harness,
      HarnessChat.Launch launch,
      Map<String, String> loginEnv,
      boolean companySocket)
      throws IOException {
    requireOpen();
    var mcpPath = mcpConfigProvider.get().apply(project, workspace);
    var effectiveLaunch =
        mcpPath != null && !mcpPath.isBlank()
            ? new HarnessChat.Launch(
                launch.mode(),
                launch.model(),
                launch.resumeSessionId(),
                launch.reads(),
                launch.stored(),
                mcpPath)
            : launch;
    var argv = harness.chat().orElseThrow().argv(effectiveLaunch);
    var subscriptionMode = !effectiveLaunch.stored();
    var socketPath = companySocket ? companySocketPathProvider.get().apply(sessionId) : null;
    var env =
        RunnerTurnParams.buildProcessEnv(
            baseEnvSupplier.get(), harness, subscriptionMode, loginEnv, socketPath);
    var workDir = workspaceResolver.apply(project, workspace).orElse(null);
    return launcher.start(
        new LaunchSpec(project, workspace, workDir, harness, argv, env, subscriptionMode));
  }

  private RunnerChatSession requireSession(Map<String, Object> params) {
    requireOpen();
    var sessionId =
        Strings.requireNonBlank(RunnerTurnParams.stringParam(params, "session"), "Session id");
    var session = sessions.get(sessionId);
    if (session == null) {
      throw new IllegalArgumentException("Unknown chat session: " + sessionId);
    }
    var threadId = RunnerTurnParams.stringParamOrNull(params, "thread_id");
    if (session.threadId != null && !session.threadId.equals(threadId)) {
      throw new IllegalArgumentException("Session does not belong to thread: " + threadId);
    }
    return session;
  }

  private void requireOpen() {
    if (closed.get()) {
      throw new IllegalStateException("Runner chat executor is closed.");
    }
  }
}
