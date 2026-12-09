/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;
import java.util.Arrays;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * The shared board state of a thread placed on its channel's board. Claim fencing tokens and lapse
 * deadlines are never part of {@code Task}: only the claimant receives them in claim and renew
 * answers.
 */
public record Task(
    Stage stage,
    String accountable,
    String needs,
    String claimant,
    Instant claimedAt,
    List<String> waitsFor,
    Limit limit) {

  public Task {
    Objects.requireNonNull(stage, "stage");
    Objects.requireNonNull(accountable, "accountable");
    waitsFor = waitsFor.stream().sorted().toList();
  }

  public enum Stage {
    READY("ready"),
    IN_PROGRESS("in_progress"),
    IN_REVIEW("in_review"),
    DONE("done"),
    DROPPED("dropped");

    private final String wire;

    Stage(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<Stage> of(String wire) {
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }

    void checkMove(Stage target, boolean asClaimant, boolean asAccountable) {
      if (this == target) {
        return;
      }
      if (target == IN_PROGRESS) {
        throw new MessagingConflictException("A task is taken by claiming it.");
      }
      if (this == IN_PROGRESS && target == READY) {
        throw new MessagingConflictException("A claimed task goes back to ready by releasing it.");
      }
      if (this == IN_PROGRESS && (target == IN_REVIEW || target == DONE)) {
        if (!asClaimant && !asAccountable) {
          throw new MessagingRefusedException(
              "Only the claimant or the accountable person moves this task.");
        }
        return;
      }
      if (target == DROPPED
          || (this == IN_REVIEW && (target == DONE || target == READY))
          || ((this == DONE || this == DROPPED) && target == READY)) {
        if (!asAccountable) {
          throw new MessagingRefusedException(
              "Only the accountable person moves this task to " + target.wire + ".");
        }
        return;
      }
      throw new MessagingConflictException(
          "A task that is " + this.wire + " cannot be moved to " + target.wire + ".");
    }
  }

  /**
   * Spend and duration budget for a task. Stored and returned on the task; spend and duration are
   * not enforced yet.
   */
  public record Limit(long cents, long seconds) {
    public Limit {
      MessagingLimits.requireLimitCents(cents);
      MessagingLimits.requireLimitSeconds(seconds);
    }
  }

  static Task map(Sqlite.Row row, int firstColumn) {
    if (row.isNull(firstColumn)) {
      return null;
    }
    var limit =
        row.isNull(firstColumn + 5)
            ? null
            : new Limit(row.integer(firstColumn + 5), row.integer(firstColumn + 6));
    return new Task(
        Stage.of(row.text(firstColumn)).orElseThrow(),
        row.text(firstColumn + 1),
        row.text(firstColumn + 2),
        row.text(firstColumn + 3),
        row.instant(firstColumn + 4),
        MessagingAccess.parseParticipants(row.text(firstColumn + 7)),
        limit);
  }
}
