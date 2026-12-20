/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Positioned;
import java.util.Map;

/**
 * A thread's computer's doors for its owner, {@code personId}, each refused to anyone else: its
 * start ({@link ComputerStarts#start}), its stop, the look at what a delete would lose and its
 * delete ({@link ComputerEnds}); a server with no turns refuses each ({@link #none}).
 */
public interface ComputerDoors {

  /** Target local workspace for an interactive agent sign-in terminal session. */
  record SignInPlace(String project, String workspace, long seq) {}

  /** {@code POST /v1/threads/{t}/computer:start}: begun, or as it is once up. */
  Positioned<ComputerStore.Begun> start(String personId, String threadId);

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
