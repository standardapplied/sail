/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.util.Objects;

/**
 * Seam invoked by {@link WakeDispatch} before {@link TurnStore#claimProactive} to ensure the target
 * thread's computer is running, capabilities are materialized, and a live chat session is open.
 */
@FunctionalInterface
public interface SessionPreparer {

  /** Preparation status for a proactive wake turn. */
  enum Status {
    READY,
    STARTING,
    UNAVAILABLE
  }

  /** Result of preparing a proactive thread session. */
  record Result(Status status, String sessionId, String container, String detail) {
    public Result {
      Objects.requireNonNull(status, "status");
    }

    public static Result ready(String sessionId, String container) {
      return new Result(
          Status.READY, Objects.requireNonNull(sessionId, "sessionId"), container, null);
    }

    public static Result starting(String detail) {
      return new Result(Status.STARTING, null, null, detail);
    }

    public static Result unavailable(String detail) {
      return new Result(Status.UNAVAILABLE, null, null, detail);
    }
  }

  Result prepare(ThreadStore.Thread thread, String agentId);
}
