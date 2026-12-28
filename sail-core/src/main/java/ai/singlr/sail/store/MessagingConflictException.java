/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/** Raised when a messaging write conflicts with existing state or a reused {@code client_id}. */
public class MessagingConflictException extends RuntimeException {

  private final String field;

  public MessagingConflictException(String message) {
    this(message, null);
  }

  public MessagingConflictException(String message, String field) {
    super(message);
    this.field = field;
  }

  public String field() {
    return field;
  }
}
