/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.util.Objects;
import java.util.function.BiFunction;

/**
 * Seam invoked by {@link WakeDispatch} before {@link TurnStore#claimProactive} to ensure the target
 * thread's computer is running, capabilities are materialized, and (for harness wakes) a live chat
 * session is open.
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

    public static Result containerReady(String container) {
      return new Result(Status.READY, null, container, null);
    }

    public static Result starting(String detail) {
      return new Result(Status.STARTING, null, null, detail);
    }

    public static Result unavailable(String detail) {
      return new Result(Status.UNAVAILABLE, null, null, detail);
    }
  }

  /** Full-session preparer distinguishing logical {@code agentId} from {@code sessionHarness}. */
  @FunctionalInterface
  interface FullPreparer {
    Result prepare(ThreadStore.Thread thread, String agentId, String sessionHarness);
  }

  Result prepare(ThreadStore.Thread thread, String agentId);

  /**
   * Prepares a running workspace computer and open chat session for logical {@code agentId} backed
   * by harness {@code sessionHarness}.
   */
  default Result prepare(ThreadStore.Thread thread, String agentId, String sessionHarness) {
    return prepare(thread, sessionHarness);
  }

  /**
   * Ensures only the thread's workspace computer is running (without opening a harness CLI chat
   * process). Used by in-process runtimes such as Helios.
   */
  default Result prepareContainerOnly(ThreadStore.Thread thread, String agentId) {
    return prepare(thread, agentId);
  }

  /** Creates a {@link SessionPreparer} with distinct full-session and container-only handlers. */
  static SessionPreparer of(
      BiFunction<ThreadStore.Thread, String, Result> full,
      BiFunction<ThreadStore.Thread, String, Result> containerOnly) {
    Objects.requireNonNull(full, "full");
    Objects.requireNonNull(containerOnly, "containerOnly");
    return of(
        (thread, agentId, sessionHarness) -> full.apply(thread, sessionHarness), containerOnly);
  }

  /**
   * Creates a {@link SessionPreparer} with logical-agent/harness full-session preparation and a
   * distinct container-only handler.
   */
  static SessionPreparer of(
      FullPreparer full, BiFunction<ThreadStore.Thread, String, Result> containerOnly) {
    Objects.requireNonNull(full, "full");
    Objects.requireNonNull(containerOnly, "containerOnly");
    return new SessionPreparer() {
      @Override
      public Result prepare(ThreadStore.Thread thread, String agentId) {
        return full.prepare(thread, agentId, agentId);
      }

      @Override
      public Result prepare(ThreadStore.Thread thread, String agentId, String sessionHarness) {
        return full.prepare(thread, agentId, sessionHarness);
      }

      @Override
      public Result prepareContainerOnly(ThreadStore.Thread thread, String agentId) {
        return containerOnly.apply(thread, agentId);
      }
    };
  }
}
