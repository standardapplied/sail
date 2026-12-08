/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.regex.Pattern;

/**
 * The derived wire identifier of a message: {@code <thread-id>.<seq>}. Messages have no stored id
 * column or secondary id index; every layer formats and parses through this type alone.
 */
public record MessageId(String threadId, long seq) {

  private static final Pattern POSITIVE_DECIMAL = Pattern.compile("[1-9][0-9]*");

  public MessageId {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(seq, "Message seq");
  }

  public String format() {
    return threadId + "." + seq;
  }

  public static MessageId parse(String raw) {
    if (raw == null) {
      throw invalid();
    }
    var dot = raw.indexOf('.');
    if (dot <= 0 || raw.indexOf('.', dot + 1) != -1) {
      throw invalid();
    }
    var threadPart = raw.substring(0, dot);
    var seqPart = raw.substring(dot + 1);
    if (!POSITIVE_DECIMAL.matcher(seqPart).matches()) {
      throw invalid();
    }
    try {
      var seq = Long.parseLong(seqPart);
      return new MessageId(threadPart, seq);
    } catch (IllegalArgumentException e) {
      throw invalid(e);
    }
  }

  private static IllegalArgumentException invalid() {
    return new IllegalArgumentException(
        "Message id must have the form <thread-id>.<seq> with a canonical UUID and positive"
            + " sequence number.");
  }

  private static IllegalArgumentException invalid(Throwable cause) {
    return new IllegalArgumentException(
        "Message id must have the form <thread-id>.<seq> with a canonical UUID and positive"
            + " sequence number.",
        cause);
  }
}
