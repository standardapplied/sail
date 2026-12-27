/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.engine.NameValidator;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Consumer;

/**
 * Worker-side RPC dispatcher implementing {@link RunnerClient.RpcHandler}. Routes computer
 * lifecycle calls to {@link RunnerComputerExecutor}, chat/turn calls to {@link RunnerChatExecutor},
 * tracks live {@link #activeComputers()}, and safely forwards streaming {@code turn.event} frames
 * and active-computer heartbeat updates once wired to {@link RunnerClient}.
 */
public final class RunnerWorker implements RunnerClient.RpcHandler, AutoCloseable {

  @FunctionalInterface
  private interface RpcAction {
    Map<String, Object> run() throws Exception;
  }

  private final RunnerComputerExecutor computers;
  private final RunnerChatExecutor chats;
  private final Map<String, Object> capabilities;
  private final AtomicReference<Runnable> activeComputersListener = new AtomicReference<>(() -> {});
  private final AtomicReference<RemoteCompanySocketProxy> companySocketProxy =
      new AtomicReference<>();
  private final AtomicReference<RemoteDocsAndCheckpoints> docsAndCheckpoints =
      new AtomicReference<>();
  private final AtomicReference<RunnerPtyHost> ptyHost = new AtomicReference<>();
  private final AtomicReference<RunnerStreamMux> streamMux = new AtomicReference<>();
  private final AtomicInteger lastReportedActive;
  private final AtomicBoolean closed = new AtomicBoolean(false);

  public RunnerWorker(
      RunnerComputerExecutor computers,
      RunnerChatExecutor chats,
      Map<String, Object> capabilities) {
    this.computers = Objects.requireNonNull(computers, "computers");
    this.chats = Objects.requireNonNull(chats, "chats");
    this.capabilities = capabilities == null ? Map.of() : Map.copyOf(capabilities);
    this.lastReportedActive = new AtomicInteger(computers.activeComputers());
  }

  /** Wires the sink receiving {@code turn.event} notifications (call before {@code runLoop}). */
  public void setTurnEventSink(Consumer<Map<String, Object>> sink) {
    chats.setEventSink(sink);
  }

  /** Wires the worker-side {@code SAIL_COMPANY_SOCKET} proxy for remote turns. */
  public void setCompanySocketProxy(RemoteCompanySocketProxy proxy) {
    companySocketProxy.set(proxy);
  }

  /** Wires worker-side {@code docs.*} and {@code checkpoint.*} RPC handling. */
  public void setDocsAndCheckpoints(RemoteDocsAndCheckpoints handler) {
    docsAndCheckpoints.set(handler);
  }

  /** Wires the worker-side embedded {@link RunnerPtyHost} for remote terminals and files. */
  public void setPtyHost(RunnerPtyHost host) {
    ptyHost.set(host);
  }

  /** Wires the worker-side binary stream multiplexer (Portals, PTY, Files). */
  public void setStreamMux(RunnerStreamMux mux) {
    var previous = streamMux.getAndSet(mux);
    if (previous != null && previous != mux) {
      previous.closeAll("replaced");
    }
  }

  /** Wires the listener invoked when {@link #activeComputers()} changes (call before runLoop). */
  public void setActiveComputersListener(Runnable listener) {
    activeComputersListener.set(listener == null ? () -> {} : listener);
  }

  public int activeComputers() {
    return computers.activeComputers();
  }

  /** Dispatches inbound binary stream frames into the active {@link RunnerStreamMux}. */
  public void onStreamFrame(RunnerStreamFrame frame) {
    Objects.requireNonNull(frame, "frame");
    var mux = streamMux.get();
    if (mux != null) {
      mux.onFrame(frame);
    }
  }

  @Override
  public Map<String, Object> handle(String method, Map<String, Object> params) throws Exception {
    if (closed.get()) {
      throw new IllegalStateException("Runner worker is closed.");
    }
    var safeParams = params == null ? Map.<String, Object>of() : params;
    var safeMethod = method == null ? "" : method;
    return switch (safeMethod) {
      case "runner.ping" -> Map.of("ok", true);
      case "runner.capabilities" -> capabilities;
      case "computer.bring_up", "computer.make" -> trackComputers(() -> handleBringUp(safeParams));
      case "computer.start" ->
          trackComputers(
              () ->
                  computers.start(
                      requireProject(safeParams),
                      requireWorkspace(safeParams),
                      optionalString(safeParams, "thread_id")));
      case "computer.stop" ->
          trackComputers(
              () ->
                  computers.stop(
                      requireProject(safeParams),
                      requireWorkspace(safeParams),
                      optionalString(safeParams, "thread_id")));
      case "computer.delete" ->
          trackComputers(
              () ->
                  computers.delete(
                      requireProject(safeParams),
                      requireWorkspace(safeParams),
                      optionalString(safeParams, "thread_id")));
      case "computer.inspect" ->
          trackComputers(
              () -> computers.inspect(requireProject(safeParams), requireWorkspace(safeParams)));
      case "computer.list" -> trackComputers(computers::list);
      case "computer.holdings" ->
          computers.holdings(
              requireProject(safeParams),
              requireWorkspace(safeParams),
              optionalString(safeParams, "thread_id"));
      case "computer.rest" ->
          trackComputers(
              () ->
                  computers.rest(
                      requireProject(safeParams),
                      requireWorkspace(safeParams),
                      optionalString(safeParams, "thread_id")));
      case "computer.retire" ->
          trackComputers(
              () ->
                  computers.retire(
                      requireProject(safeParams),
                      requireWorkspace(safeParams),
                      optionalString(safeParams, "thread_id")));
      case "turn.prepare" -> handlePrepareTurn(safeParams);
      case "auth.seed" -> handleSeedAuth(safeParams);
      case "auth.capture" ->
          computers.captureAuth(
              requireProject(safeParams),
              requireWorkspace(safeParams),
              optionalString(safeParams, "thread_id"));
      case "turn.open", "chat.open" -> handleTurnOpen(safeParams);
      case "turn.say", "chat.hand" -> chats.say(safeParams);
      case "turn.answer", "chat.answer" -> chats.answer(safeParams);
      case "turn.stop", "chat.stop" -> chats.stop(safeParams);
      case "turn.end", "chat.finish" -> handleTurnFinish(safeParams);
      case "turn.items", "chat.items" -> chats.items(safeParams);
      case "turn.sent", "chat.sent" -> chats.sent(safeParams);
      case "turn.idle", "chat.idle" -> chats.idle(safeParams);
      case "docs.ports",
          "docs.list",
          "docs.read_current",
          "docs.read_git_head",
          "docs.read_snapshot",
          "docs.snapshot_changes",
          "docs.git_head",
          "checkpoint.create",
          "checkpoint.restore",
          "checkpoint.delete" ->
          handleDocsOrCheckpoint(safeMethod, safeParams);
      case "pty.sessions" -> handlePtySessions(safeParams);
      default -> throw new IllegalArgumentException("Unknown runner RPC method: " + safeMethod);
    };
  }

  @Override
  public void close() {
    if (!closed.compareAndSet(false, true)) {
      return;
    }
    try {
      chats.close();
    } finally {
      var mux = streamMux.getAndSet(null);
      if (mux != null) {
        mux.closeAll("worker-closed");
      }
      var pty = ptyHost.getAndSet(null);
      if (pty != null) {
        pty.close();
      }
      var proxy = companySocketProxy.getAndSet(null);
      if (proxy != null) {
        proxy.close();
      }
      computers.close();
    }
  }

  private Map<String, Object> handlePtySessions(Map<String, Object> params) throws Exception {
    var host = ptyHost.get();
    if (host == null) {
      return Map.of("sessions", java.util.List.of());
    }
    return host.listSessions(
        optionalString(params, "handle"),
        optionalString(params, "project"),
        optionalString(params, "workspace"));
  }

  private Map<String, Object> handleDocsOrCheckpoint(String method, Map<String, Object> params)
      throws Exception {
    var handler = docsAndCheckpoints.get();
    if (handler == null) {
      throw new UnsupportedOperationException("Docs/checkpoint handler not configured: " + method);
    }
    return handler.handle(method, params);
  }

  private Map<String, Object> handleTurnOpen(Map<String, Object> params) throws Exception {
    var result = chats.open(params);
    var proxy = companySocketProxy.get();
    if (proxy != null
        && Boolean.TRUE.equals(params.get("company_socket"))
        && result.get("session") instanceof String sessionId) {
      var project = requireProject(params);
      var workspace = requireWorkspace(params);
      var threadId = optionalString(params, "thread_id");
      if (!threadId.isBlank()) {
        try {
          proxy.openSession(sessionId, threadId, project, workspace);
        } catch (Exception failed) {
          try {
            chats.finish(Map.of("session", sessionId, "thread_id", threadId));
          } catch (Exception ignored) {
            // best-effort rollback of registered session
          }
          throw failed;
        }
      }
    }
    return result;
  }

  private Map<String, Object> handleTurnFinish(Map<String, Object> params) throws Exception {
    var proxy = companySocketProxy.get();
    if (proxy != null && params.get("session") instanceof String sessionId) {
      proxy.closeSession(sessionId);
    }
    return chats.finish(params);
  }

  private Map<String, Object> handlePrepareTurn(Map<String, Object> params) throws Exception {
    var project = requireProject(params);
    var workspace = requireWorkspace(params);
    var threadId = optionalString(params, "thread_id");
    var harness = optionalString(params, "harness");
    var skills = new java.util.LinkedHashMap<String, String>();
    if (params.get("skills") instanceof Map<?, ?> rawSkills) {
      for (var entry : rawSkills.entrySet()) {
        if (entry.getKey() instanceof String slug && entry.getValue() instanceof String content) {
          skills.put(slug, content);
        }
      }
    }
    var mcpJson = params.get("mcp_json") instanceof String text ? text : null;
    return computers.prepareTurn(project, workspace, threadId, harness, skills, mcpJson);
  }

  private Map<String, Object> handleSeedAuth(Map<String, Object> params) throws Exception {
    var project = requireProject(params);
    var workspace = requireWorkspace(params);
    var threadId = optionalString(params, "thread_id");
    var files = params.get("files") instanceof Map<?, ?> map ? map : Map.of();
    return computers.seedAuth(project, workspace, threadId, files);
  }

  private Map<String, Object> handleBringUp(Map<String, Object> params) throws Exception {
    var project = requireProject(params);
    var workspace = requireWorkspace(params);
    var threadId = optionalString(params, "thread_id");
    var title = optionalString(params, "title");
    var shared = Boolean.TRUE.equals(params.get("shared"));
    return computers.bringUp(project, workspace, threadId, title, shared, params);
  }

  private Map<String, Object> trackComputers(RpcAction action) throws Exception {
    var result = action.run();
    var current = computers.activeComputers();
    if (lastReportedActive.getAndSet(current) != current) {
      try {
        activeComputersListener.get().run();
      } catch (RuntimeException ignored) {
        var unused = ignored;
      }
    }
    return result;
  }

  private static String requireProject(Map<String, Object> params) {
    var project = params.get("project") instanceof String value ? value : null;
    NameValidator.requireValidProjectName(project);
    return project;
  }

  private static String requireWorkspace(Map<String, Object> params) {
    var workspace = params.get("workspace") instanceof String value ? value : null;
    NameValidator.requireValidWorkspaceName(workspace);
    return workspace;
  }

  private static String optionalString(Map<String, Object> params, String key) {
    return params.get(key) instanceof String value ? value : "";
  }
}
