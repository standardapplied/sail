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

  /** {@code POST /v1/threads/{t}/computer:start}: begun, or as it is once up. */
  Positioned<ComputerStore.Begun> start(String personId, String threadId);

  /** {@code POST /v1/threads/{t}/computer:stop}: begun, or as it is once stopped. */
  Positioned<ComputerStore.Begun> stop(String personId, String threadId);

  /** {@code GET /v1/threads/{t}/computer/holdings}: what a delete would lose, read now. */
  Positioned<Map<String, Object>> holdings(String personId, String threadId);

  /** {@code POST /v1/threads/{t}/computer:delete}: begun, as {@code confirm} confirms. */
  Positioned<ComputerStore.Begun> delete(String personId, String threadId, String confirm);

  /**
   * No computers: each door refuses all but the thread's owner as {@code stores} say, and them as a
   * server that makes none.
   */
  static ComputerDoors none(MessagingRouter.Stores stores) {
    return new NoComputers(stores);
  }
}
