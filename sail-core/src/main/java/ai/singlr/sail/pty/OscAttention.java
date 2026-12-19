/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.nio.charset.StandardCharsets;
import java.util.Locale;

/**
 * Stateless OSC payload parser for {@link TermAttention}.
 *
 * <p>Recognizes {@code OSC 9} (ignoring ConEmu/Ghostty progress {@code 9;4} and CWD {@code 9;9}),
 * {@code OSC 777;notify;title;body}, {@code OSC 7501} (Program Status Protocol, including
 * capability query {@code OSC 7501;?}), and {@code OSC 133;A} (shell prompt start).
 */
final class OscAttention {

  private static final byte[] REPLY_7501_BEL =
      "\u001b]7501;?\u0007".getBytes(StandardCharsets.US_ASCII);
  private static final byte[] REPLY_7501_ST =
      "\u001b]7501;?\u001b\\".getBytes(StandardCharsets.US_ASCII);

  /** Parsed outcome of a single completed OSC payload. */
  sealed interface Parsed {
    record Query(byte[] reply) implements Parsed {}

    record Signal(PtyMessage.Attention attention) implements Parsed {}

    record StatusSet(String id, PtyMessage.Attention attention) implements Parsed {}

    record StatusClear(String id, boolean all, boolean blockedOnly) implements Parsed {}

    record PromptReset() implements Parsed {}
  }

  private OscAttention() {}

  /** Parses one OSC payload (the bytes between {@code ESC ]} and {@code BEL}/{@code ST}). */
  static Parsed parse(String payload, boolean st, long nowMillis) {
    var sep = payload.indexOf(';');
    if (sep <= 0) {
      return null;
    }
    var code = payload.substring(0, sep);
    var rest = payload.substring(sep + 1);
    return switch (code) {
      case "9" -> parseOsc9(rest, nowMillis);
      case "777" -> parseOsc777(rest, nowMillis);
      case "7501" -> parseOsc7501(rest, st, nowMillis);
      case "133" -> "A".equals(rest) || rest.startsWith("A;") ? new Parsed.PromptReset() : null;
      default -> null;
    };
  }

  private static Parsed parseOsc9(String rest, long nowMillis) {
    if ("4".equals(rest) || rest.startsWith("4;") || "9".equals(rest) || rest.startsWith("9;")) {
      return null;
    }
    var body = AttentionText.sanitize(rest, AttentionText.MAX_BODY_CHARS);
    return body.isEmpty()
        ? null
        : new Parsed.Signal(new PtyMessage.Attention("notification", "", "", body, nowMillis));
  }

  private static Parsed parseOsc777(String rest, long nowMillis) {
    if (!rest.startsWith("notify;")) {
      return null;
    }
    var content = rest.substring("notify;".length());
    var sep = content.indexOf(';');
    var title =
        AttentionText.sanitize(
            sep < 0 ? content : content.substring(0, sep), AttentionText.MAX_TITLE_CHARS);
    var body =
        sep < 0
            ? ""
            : AttentionText.sanitize(content.substring(sep + 1), AttentionText.MAX_BODY_CHARS);
    return title.isEmpty() && body.isEmpty()
        ? null
        : new Parsed.Signal(new PtyMessage.Attention("notification", "", title, body, nowMillis));
  }

  private static Parsed parseOsc7501(String rest, boolean st, long nowMillis) {
    if ("?".equals(rest)) {
      return new Parsed.Query(st ? REPLY_7501_ST : REPLY_7501_BEL);
    }
    if (rest.isEmpty()) {
      return null;
    }
    var stateVal = "";
    var kindVal = "";
    var hasId = false;
    var rawId = "";
    var title = "";
    var body = "";
    var start = 0;
    while (start <= rest.length()) {
      var colon = rest.indexOf(':', start);
      var part = colon < 0 ? rest.substring(start) : rest.substring(start, colon);
      var eq = part.indexOf('=');
      if (eq > 0) {
        var key = part.substring(0, eq).toLowerCase(Locale.ROOT);
        var val = part.substring(eq + 1);
        switch (key) {
          case "state" -> stateVal = val.toLowerCase(Locale.ROOT);
          case "kind" -> kindVal = val.toLowerCase(Locale.ROOT);
          case "id" -> {
            hasId = true;
            rawId = val;
          }
          case "title" ->
              title =
                  AttentionText.sanitize(
                      AttentionText.decodeBase64(val), AttentionText.MAX_TITLE_CHARS);
          case "msg" ->
              body =
                  AttentionText.sanitize(
                      AttentionText.decodeBase64(val), AttentionText.MAX_BODY_CHARS);
          default -> {}
        }
      }
      if (colon < 0) {
        break;
      }
      start = colon + 1;
    }
    return buildStatus(hasId, rawId, stateVal, kindVal, title, body, nowMillis);
  }

  private static Parsed buildStatus(
      boolean hasId,
      String rawId,
      String stateVal,
      String kindVal,
      String title,
      String body,
      long nowMillis) {
    var id = "";
    if (hasId) {
      if (rawId.length() > AttentionText.MAX_ID_CHARS) {
        return null;
      }
      id = AttentionText.sanitize(rawId, AttentionText.MAX_ID_CHARS);
      if (id.isEmpty() || !id.equals(rawId)) {
        return null;
      }
    }
    return switch (stateVal) {
      case "working" -> new Parsed.StatusClear(id, false, false);
      case "idle" -> new Parsed.StatusClear(id, false, true);
      case "clear" -> new Parsed.StatusClear(id, !hasId, false);
      case "blocked", "error", "done" -> {
        var why =
            "blocked".equals(stateVal) && AttentionText.ALLOWED_WHY.contains(kindVal)
                ? kindVal
                : "";
        yield new Parsed.StatusSet(
            id, new PtyMessage.Attention(stateVal, why, title, body, nowMillis));
      }
      default -> null;
    };
  }
}
