/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

/**
 * The API layer's one logging seam for unexpected failures. Every catch-all that converts an
 * unanticipated exception into a generic {@code internal} refusal must pass through here first, so
 * the full stack trace lands on stderr (the server's journal) before the wire response is reduced
 * to "sail API operation failed." — the client-facing envelope stays generic, but the operator can
 * actually diagnose the 500. Expected refusals ({@link ApiException}) carry their own structured
 * story and never travel this path.
 */
final class ApiLog {

  private ApiLog() {}

  private static final int MAX_LOG_TOKEN_LENGTH = 64;

  static void unexpected(String context, Throwable e) {
    System.err.println("  [api] Unexpected error handling " + context + ":");
    e.printStackTrace();
  }

  static void askAnswer(
      String threadId, String messageId, String clientId, String outcome, long durationMs) {
    System.err.println(
        "  [ask-answer] thread="
            + safeLogToken(threadId)
            + " message="
            + safeLogToken(messageId)
            + " client_id="
            + safeLogToken(clientId)
            + " outcome="
            + safeLogToken(outcome)
            + " duration_ms="
            + durationMs);
  }

  static String safeLogToken(String raw) {
    if (raw == null || raw.isEmpty()) {
      return "-";
    }
    var limit = Math.min(raw.length(), MAX_LOG_TOKEN_LENGTH);
    var out = new StringBuilder(limit);
    for (var i = 0; i < limit; i++) {
      var c = raw.charAt(i);
      out.append(isSafeLogChar(c) ? c : '_');
    }
    return out.toString();
  }

  private static boolean isSafeLogChar(char c) {
    return (c >= 'a' && c <= 'z')
        || (c >= 'A' && c <= 'Z')
        || (c >= '0' && c <= '9')
        || c == '.'
        || c == '_'
        || c == '-'
        || c == ':';
  }
}
