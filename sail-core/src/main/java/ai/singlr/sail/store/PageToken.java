/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.regex.Pattern;

/**
 * Opaque pagination cursor encoding a thread's {@code activity} sequence as unpadded URL base64.
 */
public final class PageToken {

  private static final Pattern POSITIVE_DECIMAL = Pattern.compile("[1-9][0-9]*");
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

  public static String encodeId(String id) {
    MessagingLimits.requireThreadId(id);
    return ENCODER.encodeToString(id.getBytes(StandardCharsets.US_ASCII));
  }

  public static String decodeId(String token) {
    if (token == null || token.isEmpty()) {
      throw invalid();
    }
    try {
      var decoded = new String(DECODER.decode(token), StandardCharsets.US_ASCII);
      MessagingLimits.requireThreadId(decoded);
      if (!encodeId(decoded).equals(token)) {
        throw invalid();
      }
      return decoded;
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
