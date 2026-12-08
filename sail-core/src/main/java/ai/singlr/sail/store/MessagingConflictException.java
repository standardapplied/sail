/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/** Raised when a messaging write conflicts with existing state or a reused {@code client_id}. */
public final class MessagingConflictException extends RuntimeException {

  public MessagingConflictException(String message) {
    super(message);
  }
}
