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
import ai.singlr.sail.harness.SubscriptionEnv;
import ai.singlr.sail.store.RunnerStore;
import java.io.BufferedWriter;
import java.io.IOException;
import java.io.Reader;
import java.nio.file.Path;
import java.util.LinkedHashMap;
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
  public Map<String, Object> open(Map<String, Object> params) {
    requireOpen();
    var project = stringParam(params, "project");
    var workspace = stringParam(params, "workspace");
    NameValidator.requireValidProjectName(project);
    NameValidator.requireValidWorkspaceName(workspace);

    var harnessName = stringParamOrDefault(params, "harness", Harnesses.DEFAULT.yamlName());
    var harness = Harnesses.of(harnessName);
    var chat =
        harness
            .chat()
            .orElseThrow(
                () ->
                    new IllegalArgumentException(
                        "Harness '" + harnessName + "' does not support chat sessions."));
    var mode = stringParamOrDefault(params, "mode", chat.modes().getFirst().name());
    Harness.Mode.named(chat.modes(), mode, harness.displayName());
    var model = validatedModel(stringParamOrNull(params, "model"));
    var sessionId = Ids.newId().toString();
    var session =
        new RunnerChatSession(
            sessionId,
            stringParamOrNull(params, "thread_id"),
            project,
            workspace,
            harness,
            chat,
            mode,
            model,
            Boolean.TRUE.equals(params.get("stored")),
            this::startSessionProcess,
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
    var text = Strings.requireNonBlank(stringParam(params, "text"), "Message text");
    var seq = session.sendMessage(text, stringParamOrNull(params, "client_id"));
    return Map.of("ok", true, "seq", seq);
  }

  @Override
  public Map<String, Object> answer(Map<String, Object> params) throws IOException {
    var session = requireSession(params);
    var requestId = Strings.requireNonBlank(stringParam(params, "request_id"), "request_id");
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
    var from = longParam(params, "from", 1L);
    var to = longParam(params, "to", Long.MAX_VALUE);
    var after = longParam(params, "after", 0L);
    var limit =
        (int) Math.clamp(longParam(params, "limit", DEFAULT_PAGE_LIMIT), 1L, MAX_PAGE_LIMIT);
    return session.readItems(from, to, after, limit);
  }

  @Override
  public Map<String, Object> sent(Map<String, Object> params) {
    var session = requireSession(params);
    var clientId = stringParam(params, "client_id");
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

  private RunningProcess startSessionProcess(
      String project, String workspace, Harness harness, HarnessChat.Launch launch)
      throws IOException {
    requireOpen();
    var argv = harness.chat().orElseThrow().argv(launch);
    var env = new LinkedHashMap<>(baseEnvSupplier.get());
    RunnerProcessLauncher.scrubRunnerCredentials(env);
    var subscriptionMode = !launch.stored();
    SubscriptionEnv.scrubApiKeys(env, harness, subscriptionMode);
    var workDir = workspaceResolver.apply(project, workspace).orElse(null);
    return launcher.start(
        new LaunchSpec(project, workspace, workDir, harness, argv, env, subscriptionMode));
  }

  private RunnerChatSession requireSession(Map<String, Object> params) {
    requireOpen();
    var sessionId = Strings.requireNonBlank(stringParam(params, "session"), "Session id");
    var session = sessions.get(sessionId);
    if (session == null) {
      throw new IllegalArgumentException("Unknown chat session: " + sessionId);
    }
    var threadId = stringParamOrNull(params, "thread_id");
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

  private static String validatedModel(String model) {
    if (model != null && !HarnessChat.Launch.isModel(model)) {
      throw new IllegalArgumentException("Invalid model name: '" + model + "'.");
    }
    return model;
  }

  private static String stringParam(Map<String, Object> params, String key) {
    return params != null && params.get(key) instanceof String value ? value : "";
  }

  private static String stringParamOrNull(Map<String, Object> params, String key) {
    var value = stringParam(params, key);
    return Strings.isBlank(value) ? null : value;
  }

  private static String stringParamOrDefault(
      Map<String, Object> params, String key, String fallback) {
    var value = stringParam(params, key);
    return Strings.isBlank(value) ? fallback : value;
  }

  private static long longParam(Map<String, Object> params, String key, long fallback) {
    return params != null && params.get(key) instanceof Number n ? n.longValue() : fallback;
  }
}
