/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.Strings;
import java.util.Set;
import java.util.concurrent.TimeUnit;

/**
 * Thread-local per-call deadline, active rotated-token sink, and optional host-side binary {@link
 * ConnectorRouter.UploadSource} context shared by {@link ConnectorRouter}, {@link OAuthApiClient},
 * and OAuth connector providers.
 */
final class OAuthCallContext {

  static final long TOOL_DEADLINE_MS = HttpApiTransport.TOTAL_DEADLINE_MS;
  static final long UPLOAD_DEADLINE_MS = 120_000L;

  private static final ThreadLocal<Long> CALL_DEADLINE_NANOS = new ThreadLocal<>();
  private static final ThreadLocal<Set<String>> ACTIVE_TOKENS = new ThreadLocal<>();
  private static final ThreadLocal<ConnectorRouter.UploadSource> ACTIVE_UPLOAD =
      new ThreadLocal<>();
  private static final ThreadLocal<Boolean> VALIDATING_UPLOAD = new ThreadLocal<>();

  private OAuthCallContext() {}

  static void begin(Set<String> tokenSink, ConnectorRouter.UploadSource uploadSource) {
    var deadlineMs = uploadSource != null ? UPLOAD_DEADLINE_MS : TOOL_DEADLINE_MS;
    CALL_DEADLINE_NANOS.set(System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(deadlineMs));
    ACTIVE_TOKENS.set(tokenSink);
    if (uploadSource != null) {
      ACTIVE_UPLOAD.set(uploadSource);
    } else {
      ACTIVE_UPLOAD.remove();
    }
  }

  static void beginUploadValidation() {
    VALIDATING_UPLOAD.set(Boolean.TRUE);
  }

  static void endUploadValidation() {
    VALIDATING_UPLOAD.remove();
  }

  static boolean hasActiveUploadSource() {
    return ACTIVE_UPLOAD.get() != null || Boolean.TRUE.equals(VALIDATING_UPLOAD.get());
  }

  static ConnectorRouter.UploadSource currentUploadSource() {
    return ACTIVE_UPLOAD.get();
  }

  static void end() {
    CALL_DEADLINE_NANOS.remove();
    ACTIVE_TOKENS.remove();
    ACTIVE_UPLOAD.remove();
    VALIDATING_UPLOAD.remove();
  }

  static long currentDeadlineNanos() {
    var existing = CALL_DEADLINE_NANOS.get();
    return existing != null
        ? existing
        : System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(TOOL_DEADLINE_MS);
  }

  static Set<String> currentTokenSink() {
    return ACTIVE_TOKENS.get();
  }

  static void recordActiveToken(String token) {
    var sink = ACTIVE_TOKENS.get();
    if (sink != null && !Strings.isBlank(token)) {
      sink.add(token);
    }
  }

  static void attachInherited(long deadlineNanos, Set<String> tokenSink) {
    CALL_DEADLINE_NANOS.set(deadlineNanos);
    if (tokenSink != null) {
      ACTIVE_TOKENS.set(tokenSink);
    }
  }

  static String headerIgnoreCase(java.util.Map<String, String> headers, String name) {
    if (headers == null) {
      return null;
    }
    for (var entry : headers.entrySet()) {
      if (entry.getKey() != null && entry.getKey().equalsIgnoreCase(name)) {
        return entry.getValue();
      }
    }
    return null;
  }

  static byte[] readExact(java.io.InputStream stream, int expected) {
    var buf = new byte[expected];
    var total = 0;
    try {
      while (total < expected) {
        var n = stream.read(buf, total, expected - total);
        if (n < 0) {
          throw new IllegalStateException(
              "Upload stream ended early after " + total + " bytes (expected " + expected + ").");
        }
        total += n;
      }
      return buf;
    } catch (java.io.IOException e) {
      throw new IllegalStateException(
          "Failed reading upload stream: " + OAuthApiSupport.safeErrorMessage(e));
    }
  }
}
