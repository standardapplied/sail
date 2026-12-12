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
 * The shared board state of a thread placed on its channel's board. {@code stageAt} is when it
 * entered its stage: when it went on the board, and at every change of stage since. Claim fencing
 * tokens and lapse deadlines are never part of {@code Task}: only the claimant receives them in
 * claim and renew answers.
 */
public record Task(
    Stage stage,
    Instant stageAt,
    String accountable,
    String needs,
    String claimant,
    Instant claimedAt,
    List<String> waitsFor,
    Limit limit) {

  public Task {
    Objects.requireNonNull(stage, "stage");
    Objects.requireNonNull(stageAt, "stageAt");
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
        row.isNull(firstColumn + 6)
            ? null
            : new Limit(row.integer(firstColumn + 6), row.integer(firstColumn + 7));
    return new Task(
        Stage.of(row.text(firstColumn)).orElseThrow(),
        row.instant(firstColumn + 1),
        row.text(firstColumn + 2),
        row.text(firstColumn + 3),
        row.text(firstColumn + 4),
        row.instant(firstColumn + 5),
        MessagingAccess.parseParticipants(row.text(firstColumn + 8)),
        limit);
  }

  /** This task as it stands in {@code stage} from {@code at}, keeping all else. */
  Task movedTo(Stage stage, Instant at, String claimant, Instant claimedAt) {
    return new Task(stage, at, accountable, needs, claimant, claimedAt, waitsFor, limit);
  }
}
