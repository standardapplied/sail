/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;

/**
 * Raised when an optimistic concurrency precondition ({@code expected_version}, {@code
 * expected_updated_at}, or {@code If-Match}) does not match the current persisted row.
 */
public final class PreconditionConflictException extends MessagingConflictException {

  private final Integer currentVersion;
  private final String updatedBy;
  private final String updatedByName;
  private final Instant updatedAt;
  private final long seq;

  public PreconditionConflictException(
      String message,
      Integer currentVersion,
      String updatedBy,
      String updatedByName,
      Instant updatedAt,
      long seq) {
    super(message);
    this.currentVersion = currentVersion;
    this.updatedBy = updatedBy;
    this.updatedByName = updatedByName;
    this.updatedAt = updatedAt;
    this.seq = seq;
  }

  public Integer currentVersion() {
    return currentVersion;
  }

  public String updatedBy() {
    return updatedBy;
  }

  public String updatedByName() {
    return updatedByName;
  }

  public Instant updatedAt() {
    return updatedAt;
  }

  public long seq() {
    return seq;
  }
}
