/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.api.Holdings;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.ExecutionException;

/**
 * Shared runner lookup, RPC invocation, and remote holdings parsing used by {@link
 * CompositeComputerMaker} and {@link HybridChatOfThread}.
 */
final class RunnerRpc {

  private RunnerRpc() {}

  static Optional<RunnerStore.Runner> assignedRunner(RunnerStore runners, String threadId) {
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
            .orElseThrow(
                () ->
                    new IllegalStateException(
                        "Assigned runner is no longer available: " + runnerId.get())));
  }

  static Map<String, Object> invoke(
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
