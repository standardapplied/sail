/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.TemplateViews;
import ai.singlr.sail.store.ThreadStore;
import java.util.Map;
import java.util.function.Supplier;

/** No computers: each door refuses all but the thread's owner, and them as a server makes none. */
record NoComputers(MessagingRouter.Stores stores) implements ComputerDoors {

  static final String SIGN_IN_UNAVAILABLE =
      "This server has no computer available for agent sign-in.";

  @Override
  public Created<ThreadStore.Thread> createThreadAndStartInTx(
      String personId,
      String channelId,
      String runnerId,
      boolean keepAlive,
      TemplateViews.ResolvedTemplate preflighted,
      Supplier<Created<ThreadStore.Thread>> creator) {
    var created = creator.get();
    if (created.created() && (runnerId != null || keepAlive)) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "This server makes no sandboxes.");
    }
    return created;
  }

  @Override
  public Positioned<ComputerStore.Begun> start(String personId, String threadId) {
    throw none(personId, threadId, ComputerStarts.NOT_OWNER);
  }

  @Override
  public Positioned<Map<String, Object>> setKeepAlive(
      String personId, String threadId, boolean keepAlive) {
    var updated = stores.computers().setKeepAlive(personId, threadId, keepAlive);
    return new Positioned<>(
        MessagingObjects.ownComputerObject(
            updated.value().computer(), updated.value().reason(), updated.value().ended()),
        updated.seq());
  }

  @Override
  public Positioned<ComputerStore.Begun> stop(String personId, String threadId) {
    throw none(personId, threadId, ComputerEnds.NOT_OWNER_STOPS);
  }

  @Override
  public Positioned<Map<String, Object>> holdings(String personId, String threadId) {
    throw none(personId, threadId, ComputerEnds.NOT_OWNER_DELETES);
  }

  @Override
  public Positioned<ComputerStore.Begun> delete(String personId, String threadId, String confirm) {
    throw none(personId, threadId, ComputerEnds.NOT_OWNER_DELETES);
  }

  @Override
  public SignInPlace prepareSignIn(String personId, String harness, String threadId) {
    if (threadId != null) {
      stores.computers().owned(personId, threadId, ThreadComputers.Words.TERMINAL.notOwner());
    }
    throw new MessagingConflictException(SIGN_IN_UNAVAILABLE);
  }

  /** Refused as {@code notOwner} to all but the thread's owner, and to them: none made here. */
  private ApiException none(String personId, String threadId, String notOwner) {
    stores.computers().owned(personId, threadId, notOwner);
    return new ApiException(ErrorCode.CONTAINER_ERROR, "This server makes no sandboxes.");
  }
}
