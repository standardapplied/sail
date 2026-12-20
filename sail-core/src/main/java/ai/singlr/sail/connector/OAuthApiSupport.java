/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.TimeUnit;

/**
 * Trusted-origin validation, deadline-enforced IP-pinned TLS transport, and sanitized provider
 * error extraction for {@link OAuthApiClient}.
 */
final class OAuthApiSupport {

  static final long TOOL_DEADLINE_MS = HttpApiTransport.TOTAL_DEADLINE_MS;
  private static final ThreadLocal<Long> CALL_DEADLINE_NANOS = new ThreadLocal<>();
  private static final ThreadLocal<Set<String>> ACTIVE_TOKENS = new ThreadLocal<>();

  private static final Set<String> TRUSTED_API_HOSTS =
      Set.of(
          "www.googleapis.com",
          "docs.googleapis.com",
          "sheets.googleapis.com",
          "gmail.googleapis.com",
          "graph.microsoft.com");

  private OAuthApiSupport() {}

  /** Installs per-tool-call deadline and rotated-token collector for the current thread. */
  static void beginCallContext(Set<String> tokenSink) {
    CALL_DEADLINE_NANOS.set(System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(TOOL_DEADLINE_MS));
    ACTIVE_TOKENS.set(tokenSink);
  }

  /** Clears per-tool-call thread context after execution finishes. */
  static void endCallContext() {
    CALL_DEADLINE_NANOS.remove();
    ACTIVE_TOKENS.remove();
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

  /**
   * Propagates caller deadline and token sink to a short-lived worker thread (e.g. Gmail batch).
   */
  static void attachInheritedContext(long deadlineNanos, Set<String> tokenSink) {
    CALL_DEADLINE_NANOS.set(deadlineNanos);
    if (tokenSink != null) {
      ACTIVE_TOKENS.set(tokenSink);
    }
  }

  static void requireTrustedApiUri(URI uri) {
    if (uri == null
        || !"https".equalsIgnoreCase(uri.getScheme())
        || uri.getRawUserInfo() != null
        || (uri.getPort() != -1 && uri.getPort() != 443)
        || uri.getHost() == null
        || !TRUSTED_API_HOSTS.contains(uri.getHost().toLowerCase(Locale.ROOT))) {
      throw new IllegalArgumentException(
          "Refusing OAuth API call to untrusted URI: " + (uri == null ? "null" : uri.getHost()));
    }
  }

  static String extractProviderError(byte[] body) {
    if (body == null || body.length == 0) {
      return "";
    }
    var raw = new String(body, StandardCharsets.UTF_8).trim();
    if (raw.isEmpty()) {
      return "";
    }
    try {
      var parsed = YamlUtil.parseMap(raw);
      if (parsed.get("error") instanceof Map<?, ?> errMap
          && errMap.get("message") instanceof String msg
          && !msg.isBlank()) {
        return truncate(msg.trim(), 240);
      }
      if (parsed.get("error_description") instanceof String desc && !desc.isBlank()) {
        return truncate(desc.trim(), 240);
      }
      if (parsed.get("error") instanceof String err && !err.isBlank()) {
        return truncate(err.trim(), 240);
      }
    } catch (RuntimeException ignored) {
      // Non-JSON upstream error body; fall back to bounded plain snippet.
    }
    return truncate(raw.replaceAll("[\\r\\n]+", " "), 200);
  }

  static String safeErrorMessage(Exception e) {
    var msg = e.getMessage();
    return Strings.isBlank(msg) ? e.getClass().getSimpleName() : truncate(msg, 240);
  }

  /**
   * Reuses {@link HttpApiTransport}'s IP-pinned TLS + {@code DeadlineInputStream} engine so every
   * Google/Microsoft call shares one hard wall-clock deadline with zero streaming hang or FD churn.
   */
  static OAuthApiClient.BinaryHttpTransport pinnedApiTransport(TransportValidator validator) {
    return (method, uri, headers, body, maxResponseBytes) -> {
      var pinned = validator.resolveAndValidateHttpUrl(uri.toString());
      var result =
          HttpApiTransport.sendPinnedBytes(
              method, uri, pinned, headers, body, maxResponseBytes, currentDeadlineNanos());
      return new OAuthApiClient.BinaryHttpTransport.BinaryResponse(
          result.status(), result.headers(), result.body(), result.truncated());
    };
  }

  /** Formats a downloaded binary/text payload into a bounded JSON-safe tool response map. */
  static Map<String, Object> buildDownloadResult(
      String idKey,
      String id,
      String name,
      String mimeType,
      OAuthApiClient.BinaryHttpTransport.BinaryResponse downloaded) {
    var out = new java.util.LinkedHashMap<String, Object>();
    out.put(idKey, id);
    if (name != null) {
      out.put("name", name);
    }
    out.put("mime_type", mimeType);
    var body = downloaded.body();
    var truncated = downloaded.truncated();
    if (isTextMime(mimeType)) {
      if (body.length > OAuthApiClient.MAX_TEXT_DOWNLOAD_BYTES) {
        body = java.util.Arrays.copyOf(body, OAuthApiClient.MAX_TEXT_DOWNLOAD_BYTES);
        truncated = true;
      }
      out.put("size_bytes", body.length);
      out.put("content", new String(body, StandardCharsets.UTF_8));
    } else {
      out.put("size_bytes", body.length);
      out.put("content_base64", java.util.Base64.getEncoder().encodeToString(body));
    }
    if (truncated) {
      out.put("truncated", true);
    }
    return out;
  }

  static boolean isTextMime(String mimeType) {
    if (mimeType == null) {
      return false;
    }
    var semi = mimeType.indexOf(';');
    var base = (semi >= 0 ? mimeType.substring(0, semi) : mimeType).trim().toLowerCase(Locale.ROOT);
    return base.startsWith("text/")
        || base.equals("application/json")
        || base.equals("application/xml")
        || base.equals("application/csv");
  }

  private static String truncate(String s, int max) {
    return s.length() <= max ? s : s.substring(0, max) + "...";
  }
}
