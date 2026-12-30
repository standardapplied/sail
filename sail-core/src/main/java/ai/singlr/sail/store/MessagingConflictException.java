/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/** Raised when a messaging write conflicts with existing state or a reused {@code client_id}. */
public class MessagingConflictException extends RuntimeException {

  private final String field;
  private final String remedy;

  public MessagingConflictException(String message) {
    this(message, null, null);
  }

  public MessagingConflictException(String message, String field) {
    this(message, field, null);
  }

  public MessagingConflictException(String message, String field, String remedy) {
    super(message);
    this.field = field;
    this.remedy = remedy;
  }

  public String field() {
    return field;
  }

  public String remedy() {
    return remedy;
  }
}
