/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

/** Input sanitization helpers for {@link TransportValidator}. */
final class TransportSanitizer {

  private TransportSanitizer() {}

  static void requireNoControlChars(String value, String field) {
    if (value == null) {
      throw new IllegalArgumentException(field + " must not be null.");
    }
    for (var i = 0; i < value.length(); i++) {
      if (Character.isISOControl(value.charAt(i))) {
        throw new IllegalArgumentException(field + " must not contain control characters.");
      }
    }
  }
}
