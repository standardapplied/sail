/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.regex.Pattern;

/**
 * Opaque pagination cursors as unpadded URL base64: a thread's {@code activity} for a channel's
 * threads, and a {@link Position} for a channel's board and a person's inbox.
 */
public final class PageToken {

  private static final Pattern POSITIVE_DECIMAL = Pattern.compile("[1-9][0-9]*");
  private static final Pattern NON_NEGATIVE_DECIMAL = Pattern.compile("0|[1-9][0-9]{0,18}");
  private static final Base64.Encoder ENCODER = Base64.getUrlEncoder().withoutPadding();
  private static final Base64.Decoder DECODER = Base64.getUrlDecoder();

  private PageToken() {}

  public static String encode(long activity) {
    MessagingLimits.requirePositiveSeq(activity, "Page token activity");
    return ENCODER.encodeToString(Long.toString(activity).getBytes(StandardCharsets.US_ASCII));
  }

  public static long decode(String token) {
    if (token == null || token.isEmpty()) {
      throw invalid();
    }
    try {
      var decoded = new String(DECODER.decode(token), StandardCharsets.US_ASCII);
      if (!POSITIVE_DECIMAL.matcher(decoded).matches()) {
        throw invalid();
      }
      var activity = Long.parseLong(decoded);
      if (!encode(activity).equals(token)) {
        throw invalid();
      }
      return activity;
    } catch (IllegalArgumentException e) {
      throw invalid(e);
    }
  }

  /**
   * Which page a {@link Position} is a place in, each with its tag, which opens the token's text,
   * and the greatest order a place of it has: a channel's board, untagged since it was first issued
   * (its greatest order a {@code ready} card's), and a person's inbox (an open item's). A token of
   * one is refused by the other.
   */
  public enum Scope {
    BOARD("", 3L),
    INBOX("inbox.", 1L),
    INBOX_DONE("inbox-done.", 0L),
    INBOX_NEEDS_YOU("inbox-needs-you.", 0L),
    TASKS("tasks.", 3L),
    CHILDREN("children.", 0L),
    THREADS("threads.", 0L),
    RUNNING("running.", 0L),
    RUNNING_TURNS("running-turns.", 0L),
    ROUTINE_RUNS("routine-runs.", 0L);

    private final String tag;
    private final long maxOrder;

    Scope(String tag, long maxOrder) {
      this.tag = tag;
      this.maxOrder = maxOrder;
    }
  }

  /**
   * Where a row stands in a page read in descending order of all three: its group's {@code order},
   * a time in epoch milliseconds, and its id. On a channel's board the group is the stage's {@code
   * board_order} (3 {@code ready}, 2 {@code in_progress}, 1 {@code in_review}, 0 {@code done}), the
   * time when the task entered it and the id its thread's; in an inbox, 1 an open item and 0 a
   * snoozed one, the time the item's {@code at} and the id the item's.
   */
  public record Position(long order, long millis, String id) {}

  /**
   * {@code position} in {@code scope} as unpadded URL base64 of {@code <tag><order>.<millis>.<id>}.
   */
  public static String encodePosition(Scope scope, Position position) {
    if (position.order() < 0L || position.order() > scope.maxOrder || position.millis() < 0L) {
      throw invalid();
    }
    try {
      Ids.requireUuid(position.id());
    } catch (IllegalArgumentException e) {
      throw invalid(e);
    }
    var text = scope.tag + position.order() + "." + position.millis() + "." + position.id();
    return ENCODER.encodeToString(text.getBytes(StandardCharsets.US_ASCII));
  }

  /** The position of {@code scope} that {@code token} names: one the server made for it. */
  public static Position decodePosition(Scope scope, String token) {
    if (token == null || token.isEmpty()) {
      throw invalid();
    }
    try {
      var decoded = new String(DECODER.decode(token), StandardCharsets.US_ASCII);
      if (!decoded.startsWith(scope.tag)) {
        throw invalid();
      }
      var parts = decoded.substring(scope.tag.length()).split("\\.", 3);
      if (parts.length != 3 || !NON_NEGATIVE_DECIMAL.matcher(parts[1]).matches()) {
        throw invalid();
      }
      var position = new Position(Long.parseLong(parts[0]), Long.parseLong(parts[1]), parts[2]);
      if (!encodePosition(scope, position).equals(token)) {
        throw invalid();
      }
      return position;
    } catch (IllegalArgumentException e) {
      throw invalid(e);
    }
  }

  private static IllegalArgumentException invalid() {
    return new IllegalArgumentException("Page token must be a valid opaque cursor.");
  }

  private static IllegalArgumentException invalid(Throwable cause) {
    return new IllegalArgumentException("Page token must be a valid opaque cursor.", cause);
  }
}
