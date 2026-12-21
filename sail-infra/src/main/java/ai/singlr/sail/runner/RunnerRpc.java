/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.api.Holdings;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.ExecutionException;

/**
 * Shared runner lookup, owner-gate enforcement, RPC invocation, and remote holdings parsing used
 * across {@link CompositeComputerMaker}, {@link HybridChatOfThread}, and control-plane thread
 * surfaces.
 */
public final class RunnerRpc {

  /** Thrown when a thread's assigned runner has been revoked. */
  public static final class RevokedRunnerException extends MessagingConflictException {
    public RevokedRunnerException(String runnerId) {
      super(
          "Assigned runner ("
              + runnerId
              + ") has been revoked; delete this computer to recreate it elsewhere.");
    }
  }

  private RunnerRpc() {}

  /** Returns {@code first} when non-null, otherwise {@code second} (both may be null). */
  public static String coalesce(String first, String second) {
    return first != null ? first : second;
  }

  /** Returns whether {@code threadId} points to a runner that has since been revoked. */
  public static boolean isRevoked(RunnerStore runners, String threadId) {
    if (threadId == null) {
      return false;
    }
    var runnerId = runners.runnerOfThread(threadId);
    return runnerId.isPresent() && runners.findById(runnerId.get()).isEmpty();
  }

  public static Optional<RunnerStore.Runner> assignedRunner(RunnerStore runners, String threadId) {
    if (threadId == null) {
      return Optional.empty();
    }
    var runnerId = runners.runnerOfThread(threadId);
    if (runnerId.isEmpty()) {
      return Optional.empty();
    }
    return Optional.of(
        runners
            .findById(runnerId.get())
            .orElseThrow(() -> new RevokedRunnerException(runnerId.get())));
  }

  /** Enforces the strict owner-only gate on {@code personal_mac} runners. */
  public static void enforceOwnerGate(RunnerStore.Runner runner, String ownerId) {
    if (!runner.isPersonalMac()) {
      return;
    }
    if (ownerId == null || !runner.ownerId().equals(ownerId)) {
      throw new MessagingRefusedException(
          "Personal Mac runners are strictly private to their owner.");
    }
  }

  public static Map<String, Object> invoke(
      RunnerRegistry registry,
      String runnerId,
      String method,
      Map<String, Object> params,
      Duration timeout)
      throws Exception {
    try {
      return registry.rpc(runnerId, method, params, timeout).get();
    } catch (ExecutionException e) {
      if (e.getCause() instanceof Exception cause) {
        throw cause;
      }
      throw new IOException("Remote runner RPC failed: " + method, e.getCause());
    }
  }

  /**
   * Parses a remote {@code computer.holdings} RPC response into {@link Holdings}, failing closed
   * via {@link Holdings#unreadFor} whenever {@code unreadable} is reported or {@code repositories}
   * is absent or malformed.
   */
  static Holdings parseHoldings(Map<String, Object> result) {
    if (result == null) {
      return Holdings.unreadFor("Remote runner returned no holdings response");
    }
    if (result.get("unreadable") instanceof String reason) {
      return Holdings.unreadFor(reason);
    }
    if (!(result.get("repositories") instanceof List<?> rawList)) {
      return Holdings.unreadFor("Remote runner omitted holdings repositories");
    }
    var repositories = new ArrayList<Holdings.Repository>(rawList.size());
    for (var entry : rawList) {
      if (!(entry instanceof Map<?, ?> repoMap)
          || !(repoMap.get("path") instanceof String path)
          || path.isBlank()) {
        return Holdings.unreadFor("Remote runner returned malformed holdings");
      }
      var missing = Boolean.TRUE.equals(repoMap.get("missing"));
      var uncommitted = parseListed(repoMap.get("uncommitted"));
      var untracked = parseListed(repoMap.get("untracked"));
      var stashes = parseListed(repoMap.get("stashes"));
      var unpushed = parseListed(repoMap.get("unpushed"));
      if (uncommitted == null || untracked == null || stashes == null || unpushed == null) {
        return Holdings.unreadFor("Remote runner returned malformed holdings");
      }
      var digest = repoMap.get("digest") instanceof String value ? value : "";
      repositories.add(
          new Holdings.Repository(
              path, missing, uncommitted, untracked, stashes, unpushed, digest));
    }
    return new Holdings(repositories, Optional.empty());
  }

  private static Holdings.Listed parseListed(Object raw) {
    if (raw == null) {
      return new Holdings.Listed(List.of(), 0L);
    }
    if (!(raw instanceof Map<?, ?> map)) {
      return null;
    }
    if (!(map.get("count") instanceof Number count)) {
      return null;
    }
    var shown = new ArrayList<String>();
    if (map.get("shown") instanceof List<?> rawShown) {
      for (var item : rawShown) {
        if (!(item instanceof String text)) {
          return null;
        }
        shown.add(text);
      }
    } else if (map.get("shown") != null) {
      return null;
    }
    return new Holdings.Listed(shown, Math.max(0L, count.longValue()));
  }
}
