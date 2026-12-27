/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.CompanySocketMount;
import ai.singlr.sail.engine.ContainerSailBinary;
import ai.singlr.sail.engine.PersonAuthMount;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.ThreadAgents;
import java.io.IOException;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeoutException;
import java.util.function.BiConsumer;
import java.util.function.Predicate;

/**
 * Manages live per-turn scoped {@link SailCompanySocket} listeners mounted into isolated (non-
 * shared) Incus thread containers via {@link CompanySocketMount}. Each turn gets a fresh {@link
 * SailCompanyActions} bound strictly to the thread's owner, channel, spawn depth, and active
 * approval policy; socket close is session-fenced and non-blocking so {@code ChatLog.Tap} never
 * stalls while a stale turn can never tear down a newer turn's socket.
 */
public final class CompanySocketHub implements AutoCloseable {

  private record ActiveSocket(
      String threadId, String sessionId, SailCompanySocket socket, SailCompanyActions actions) {}

  private final CompanyStores stores;
  private final RoutineStore routines;
  private final ShellExec shell;
  private final Path locksDir;
  private final Path hostRoot;
  private final BiConsumer<String, String> onChildSpawned;
  private final Predicate<String> isRemoteThread;
  private final ConcurrentHashMap<String, Object> threadLocks = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, ActiveSocket> byThread = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, ActiveSocket> bySession = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, Set<String>> pendingApprovalKeys =
      new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, Map<String, SailCompanyActions.EditedOverride>>
      pendingEditedOverrides = new ConcurrentHashMap<>();

  public CompanySocketHub(
      CompanyStores stores,
      ThreadAgents agents,
      RoutineStore routines,
      ShellExec shell,
      Path locksDir,
      Path hostRoot,
      BiConsumer<String, String> onChildSpawned) {
    this(stores, agents, routines, shell, locksDir, hostRoot, onChildSpawned, ignored -> false);
  }

  public CompanySocketHub(
      CompanyStores stores,
      ThreadAgents agents,
      RoutineStore routines,
      ShellExec shell,
      Path locksDir,
      Path hostRoot,
      BiConsumer<String, String> onChildSpawned,
      Predicate<String> isRemoteThread) {
    this.stores = Objects.requireNonNull(stores, "stores");
    Objects.requireNonNull(agents, "agents");
    this.routines = routines;
    this.shell = Objects.requireNonNull(shell, "shell");
    this.locksDir = Objects.requireNonNull(locksDir, "locksDir");
    this.hostRoot = Objects.requireNonNull(hostRoot, "hostRoot");
    this.onChildSpawned = onChildSpawned == null ? (t, o) -> {} : onChildSpawned;
    this.isRemoteThread = isRemoteThread == null ? ignored -> false : isRemoteThread;
  }

  /**
   * Returns the deterministic container-side socket path for {@code sessionId} so {@code
   * ChatLaunch} can inject {@code SAIL_COMPANY_SOCKET} once per chat process and reuse it across
   * subsequent turns in the same session.
   */
  public String containerSocketPath(String sessionId) {
    if (Strings.isBlank(sessionId)) {
      return null;
    }
    return CompanySocketMount.containerSocketPath(sessionId);
  }

  /**
   * Queues a single-use approved action key to be consumed when {@code threadId}'s next turn opens.
   */
  public void grantApprovalKey(String threadId, String approvalKey) {
    grantApproval(threadId, approvalKey, null, null);
  }

  /**
   * Queues a single-use approved action key and optional human-edited {@code post_message} override
   * (K3c) to be consumed when {@code threadId}'s next turn opens.
   */
  public void grantApproval(
      String threadId, String approvalKey, String editedKey, String editedText) {
    if (Strings.isBlank(threadId)) {
      return;
    }
    synchronized (lockFor(threadId)) {
      if (!Strings.isBlank(approvalKey)
          && !Strings.isBlank(editedKey)
          && !Strings.isBlank(editedText)) {
        pendingEditedOverrides
            .computeIfAbsent(threadId, ignored -> new LinkedHashMap<>())
            .put(
                approvalKey,
                new SailCompanyActions.EditedOverride(approvalKey, editedKey, editedText));
        return;
      }
      if (!Strings.isBlank(approvalKey)) {
        pendingApprovalKeys
            .computeIfAbsent(threadId, ignored -> ConcurrentHashMap.newKeySet())
            .add(approvalKey);
      }
    }
  }

  /**
   * Ensures {@code container} has its company socket directory mounted (for local threads) or
   * registers a host-brokered remote scope (for remote runner threads) for the active turn on
   * {@code threadId}/{@code sessionId}. Refuses template containers and shared multi-thread ({@code
   * shared=1}) containers to preserve strict per-thread scope isolation.
   */
  public void openForTurn(String threadId, String sessionId, String container) {
    if (Strings.isBlank(threadId)
        || Strings.isBlank(sessionId)
        || Strings.isBlank(container)
        || PersonAuthMount.isTemplate(container)) {
      return;
    }
    java.util.Optional<ai.singlr.sail.store.ThreadStore.Thread> threadOpt;
    try {
      threadOpt = stores.threads().findShared(threadId);
    } catch (IllegalArgumentException invalidId) {
      return;
    }
    if (threadOpt.isEmpty()) {
      return;
    }
    var thread = threadOpt.get();
    if (thread.computer() != null && thread.computer().shared()) {
      return;
    }
    var remote = isRemoteThread.test(threadId);
    synchronized (lockFor(threadId)) {
      closeActiveLocked(byThread.remove(threadId), true);
      var priorSession = bySession.remove(sessionId);
      if (priorSession != null) {
        byThread.remove(priorSession.threadId(), priorSession);
        closeQuietly(priorSession.socket(), true);
      }
      try {
        var scope = CompanyScopeBuilder.build(stores, routines, thread, sessionId);
        var spawner = ThreadSpawner.overThreadStoreAtomic(stores.threads(), stores.messages());
        var granted = pendingApprovalKeys.remove(threadId);
        var approvedKeys = granted == null ? Set.<String>of() : Set.copyOf(granted);
        var overrides = pendingEditedOverrides.remove(threadId);
        var editedOverrides =
            overrides == null
                ? List.<SailCompanyActions.EditedOverride>of()
                : List.copyOf(overrides.values());
        var actions =
            new SailCompanyActions(
                    stores,
                    scope,
                    spawner,
                    approvedKeys,
                    editedOverrides,
                    spawned -> onChildSpawned.accept(spawned.threadId(), thread.ownerId()))
                .withWorkspaceContainer(container);
        SailCompanySocket socket = null;
        if (!remote) {
          var hostDir = CompanySocketMount.ensureAttached(shell, locksDir, hostRoot, container);
          ContainerSailBinary.syncAllQuietly(shell, container);
          var hostSock = hostDir.resolve(CompanySocketMount.socketFileName(sessionId));
          socket = SailCompanySocket.startForContainer(hostSock, actions);
        }
        var active = new ActiveSocket(threadId, sessionId, socket, actions);
        byThread.put(threadId, active);
        bySession.put(sessionId, active);
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
      } catch (IOException | TimeoutException | RuntimeException failed) {
        System.err.println(
            "  [company-socket] Could not open scoped socket for thread "
                + threadId
                + " in "
                + container
                + ": "
                + failed.getMessage());
      }
    }
  }

  /**
   * Executes one JSON request forwarded from a remote runner's local {@code SAIL_COMPANY_SOCKET}
   * proxy strictly inside the active turn scope registered for {@code (threadId, sessionId)}.
   * Callers MUST verify runner-to-thread ownership before invoking this method.
   */
  public String executeRemoteCall(String threadId, String sessionId, String requestJson) {
    if (Strings.isBlank(threadId) || Strings.isBlank(sessionId) || Strings.isBlank(requestJson)) {
      return ai.singlr.sail.config.YamlUtil.dumpJson(
          CompanyReadActions.error("Invalid company socket request."));
    }
    var active = bySession.get(sessionId);
    if (active == null || !threadId.equals(active.threadId())) {
      return ai.singlr.sail.config.YamlUtil.dumpJson(
          CompanyReadActions.error(
              "No active company socket session for thread " + threadId + "."));
    }
    var response =
        CompanyWire.dispatchLine(
            requestJson, SailCompanySocket.MAX_REQUEST_BYTES, active.actions());
    return ai.singlr.sail.config.YamlUtil.dumpJson(response);
  }

  /** Closes and unlinks the active company socket for {@code threadId} without blocking callers. */
  public void closeForThread(String threadId) {
    closeForThread(threadId, null);
  }

  /**
   * Session-fenced non-blocking close: when {@code expectedSessionId} is non-blank, only closes if
   * the currently active socket belongs to that session so a timed-out or stale turn never closes a
   * newer turn's socket.
   */
  public void closeForThread(String threadId, String expectedSessionId) {
    if (threadId == null) {
      return;
    }
    synchronized (lockFor(threadId)) {
      var active = byThread.get(threadId);
      if (active == null) {
        return;
      }
      if (!Strings.isBlank(expectedSessionId) && !expectedSessionId.equals(active.sessionId())) {
        return;
      }
      byThread.remove(threadId, active);
      closeActiveLocked(active, true);
    }
  }

  /** Closes and unlinks the active company socket for {@code sessionId}, if any. */
  public void closeForSession(String sessionId) {
    if (sessionId == null) {
      return;
    }
    var active = bySession.get(sessionId);
    if (active == null) {
      return;
    }
    closeForThread(active.threadId(), sessionId);
  }

  /** Returns the active {@link SailCompanyActions} for {@code threadId}, if open. */
  public Optional<SailCompanyActions> activeActions(String threadId) {
    if (threadId == null) {
      return Optional.empty();
    }
    var active = byThread.get(threadId);
    return active == null ? Optional.empty() : Optional.of(active.actions());
  }

  @Override
  public void close() {
    for (var threadId : Set.copyOf(byThread.keySet())) {
      synchronized (lockFor(threadId)) {
        closeActiveLocked(byThread.remove(threadId), false);
      }
    }
    for (var sessionId : Set.copyOf(bySession.keySet())) {
      var remaining = bySession.remove(sessionId);
      if (remaining != null) {
        closeQuietly(remaining.socket(), false);
      }
    }
  }

  private void closeActiveLocked(ActiveSocket active, boolean nonBlocking) {
    if (active == null) {
      return;
    }
    bySession.remove(active.sessionId(), active);
    closeQuietly(active.socket(), nonBlocking);
  }

  private Object lockFor(String threadId) {
    return threadLocks.computeIfAbsent(threadId, ignored -> new Object());
  }

  /** Best-effort sweep of stale company socket directories left behind by a prior host crash. */
  static void sweepStaleSocketsQuietly(Path companySocketsDir) {
    try {
      CompanySocketMount.sweepStaleSockets(companySocketsDir);
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }

  static ApprovalPolicy mapPolicy(RoutineTypes.ApprovalPolicy policy) {
    return CompanyScopeBuilder.mapPolicy(policy);
  }

  private static void closeQuietly(SailCompanySocket socket, boolean nonBlocking) {
    if (socket == null) {
      return;
    }
    try {
      if (nonBlocking) {
        socket.closeNonBlocking();
      } else {
        socket.close();
      }
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }
}
