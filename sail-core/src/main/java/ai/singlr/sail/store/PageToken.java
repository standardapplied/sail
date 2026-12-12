/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.regex.Pattern;

/**
 * Opaque pagination cursors as unpadded URL base64: a thread's {@code activity} for a channel's
 * threads, and a card's {@link BoardPosition} for its board.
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
   * Where a card stands on a channel's board: its stage's {@code board_order} (3 {@code ready}, 2
   * {@code in_progress}, 1 {@code in_review}, 0 {@code done}), when it entered that stage, in epoch
   * milliseconds, and its thread's id. The board is read in descending order of all three.
   */
  public record BoardPosition(long order, long stageAtMillis, String threadId) {}

  /** {@code position} as unpadded URL base64 of {@code <order>.<stage_at millis>.<thread id>}. */
  public static String encodeBoard(BoardPosition position) {
    if (position.order() < 0L || position.order() > 3L || position.stageAtMillis() < 0L) {
      throw invalid();
    }
    MessagingLimits.requireThreadId(position.threadId());
    var text = position.order() + "." + position.stageAtMillis() + "." + position.threadId();
    return ENCODER.encodeToString(text.getBytes(StandardCharsets.US_ASCII));
  }

  public static BoardPosition decodeBoard(String token) {
    if (token == null || token.isEmpty()) {
      throw invalid();
    }
    try {
      var decoded = new String(DECODER.decode(token), StandardCharsets.US_ASCII);
      var parts = decoded.split("\\.", 3);
      if (parts.length != 3 || !NON_NEGATIVE_DECIMAL.matcher(parts[1]).matches()) {
        throw invalid();
      }
      var position =
          new BoardPosition(Long.parseLong(parts[0]), Long.parseLong(parts[1]), parts[2]);
      if (!encodeBoard(position).equals(token)) {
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
