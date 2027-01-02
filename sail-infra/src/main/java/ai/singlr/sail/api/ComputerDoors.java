/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.TemplateViews;
import ai.singlr.sail.store.ThreadStore;
import java.util.Map;
import java.util.function.Supplier;

/**
 * A thread's computer's doors for its owner, {@code personId}, each refused to anyone else: its
 * start ({@link ComputerStarts#start}), its stop, the look at what a delete would lose and its
 * delete ({@link ComputerEnds}); a server with no turns refuses each ({@link #none}).
 */
public interface ComputerDoors {

  /** Target local workspace for an interactive agent sign-in terminal session. */
  record SignInPlace(String project, String workspace, long seq, String runnerId) {
    public SignInPlace(String project, String workspace, long seq) {
      this(project, workspace, seq, null);
    }
  }

  /** {@code POST /v1/threads/{t}/computer:start}: begun, or as it is once up. */
  Positioned<ComputerStore.Begun> start(String personId, String threadId);

  /**
   * {@code POST /v1/threads/{t}/computer:start} targeting an optional explicit {@code runnerId}.
   */
  default Positioned<ComputerStore.Begun> start(String personId, String threadId, String runnerId) {
    return start(personId, threadId, runnerId, null);
  }

  /**
   * {@code POST /v1/threads/{t}/computer:start} targeting an optional explicit {@code runnerId} and
   * optional {@code keepAlive} flag.
   */
  default Positioned<ComputerStore.Begun> start(
      String personId, String threadId, String runnerId, Boolean keepAlive) {
    return start(personId, threadId);
  }

  /** {@code PATCH /v1/threads/{t}/computer}: toggles {@code keep_alive} for the thread's owner. */
  Positioned<Map<String, Object>> setKeepAlive(String personId, String threadId, boolean keepAlive);

  /**
   * Verifies an optional requested {@code runnerId} is usable by {@code personId}; no-op if null.
   */
  default void requireUsableRunner(String personId, String runnerId) {}

  /**
   * Pre-flights runner, template access, and host readiness before opening the write transaction
   * for a thread creation that immediately starts a sandbox ({@code runnerId != null ||
   * keepAlive}). Returns the preflighted project slug, or {@code null} when not resolved.
   */
  default TemplateViews.ResolvedTemplate preflightThreadStart(
      String personId, String channelId, String runnerId, String template) {
    requireUsableRunner(personId, runnerId);
    return null;
  }

  /**
   * Runs {@code creator} and, when a new thread was created with {@code runnerId != null ||
   * keepAlive}, writes its {@code starting} sandbox row inside the caller's active SQLite write
   * transaction so any refusal rolls back the thread atomically and {@code 201 Created} carries the
   * starting sandbox and final {@code Seq}.
   */
  default Created<ThreadStore.Thread> createThreadAndStartInTx(
      String personId,
      String channelId,
      String runnerId,
      boolean keepAlive,
      TemplateViews.ResolvedTemplate preflighted,
      Supplier<Created<ThreadStore.Thread>> creator) {
    return creator.get();
  }

  /** Schedules background bring-up for a newly created thread whose sandbox began in-tx. */
  default void scheduleThreadStart(String threadId) {}

  /** {@code POST /v1/threads/{t}/computer:stop}: begun, or as it is once stopped. */
  Positioned<ComputerStore.Begun> stop(String personId, String threadId);

  /** {@code GET /v1/threads/{t}/computer/holdings}: what a delete would lose, read now. */
  Positioned<Map<String, Object>> holdings(String personId, String threadId);

  /** {@code POST /v1/threads/{t}/computer:delete}: begun, as {@code confirm} confirms. */
  Positioned<ComputerStore.Begun> delete(String personId, String threadId, String confirm);

  /**
   * Prepares a running local workspace owned by {@code personId} where {@code harness}'s sign-in
   * can run: preferring {@code threadId}'s running computer (or starting it) when given, else
   * reusing an already-running local computer offering {@code harness} or starting a reusable
   * per-person sign-in workspace.
   */
  SignInPlace prepareSignIn(String personId, String harness, String threadId);

  /**
   * No computers: each door refuses all but the thread's owner as {@code stores} say, and them as a
   * server that makes none.
   */
  static ComputerDoors none(MessagingRouter.Stores stores) {
    return new NoComputers(stores);
  }
}
