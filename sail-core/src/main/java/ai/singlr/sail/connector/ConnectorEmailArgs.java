/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

/** Email recipient list validation and RFC 2822 UTF-8 MIME encoding for OAuth mail connectors. */
final class ConnectorEmailArgs {

  private static final Pattern SAFE_EMAIL =
      Pattern.compile(
          "[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]{1,64}@"
              + "[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
              + "(?:\\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+");

  private ConnectorEmailArgs() {}

  static List<String> requireEmailList(Map<String, Object> args, String key, int maxItems) {
    var list = optionalEmailList(args, key, maxItems);
    if (list.isEmpty()) {
      throw new IllegalArgumentException(
          "Argument '" + key + "' must include at least one email address.");
    }
    return list;
  }

  static List<String> optionalEmailList(Map<String, Object> args, String key, int maxItems) {
    if (args == null || !args.containsKey(key) || args.get(key) == null) {
      return List.of();
    }
    var raw = args.get(key);
    List<?> items;
    if (raw instanceof String single) {
      items = List.of(single);
    } else if (raw instanceof List<?> list) {
      items = list;
    } else {
      throw new IllegalArgumentException(
          "Argument '" + key + "' must be an email string or list of email strings.");
    }
    if (items.size() > maxItems) {
      throw new IllegalArgumentException(
          "Argument '" + key + "' accepts at most " + maxItems + " addresses.");
    }
    var out = new ArrayList<String>(items.size());
    for (var item : items) {
      if (!(item instanceof String s)) {
        throw new IllegalArgumentException("Every item in '" + key + "' must be a string.");
      }
      var trimmed = s.trim();
      ConnectorArgs.rejectLineBreaks(key, trimmed);
      if (!SAFE_EMAIL.matcher(trimmed).matches() || trimmed.contains("..")) {
        throw new IllegalArgumentException("Invalid email address in '" + key + "': " + trimmed);
      }
      out.add(trimmed);
    }
    return List.copyOf(out);
  }

  /** Builds a safe Base64URL-encoded RFC 2822 UTF-8 plain-text message for Gmail draft/send. */
  static String buildRfc2822Base64Url(
      List<String> to, List<String> cc, List<String> bcc, String subject, String body) {
    var msg = new StringBuilder();
    msg.append("To: ").append(String.join(", ", to)).append("\r\n");
    if (!cc.isEmpty()) {
      msg.append("Cc: ").append(String.join(", ", cc)).append("\r\n");
    }
    if (!bcc.isEmpty()) {
      msg.append("Bcc: ").append(String.join(", ", bcc)).append("\r\n");
    }
    msg.append("Subject: ").append(encodeRfc2047(subject)).append("\r\n");
    msg.append("MIME-Version: 1.0\r\n");
    msg.append("Content-Type: text/plain; charset=UTF-8\r\n");
    msg.append("Content-Transfer-Encoding: 8bit\r\n");
    msg.append("\r\n");
    msg.append(body);
    return Base64.getUrlEncoder()
        .withoutPadding()
        .encodeToString(msg.toString().getBytes(StandardCharsets.UTF_8));
  }

  private static String encodeRfc2047(String subject) {
    for (var i = 0; i < subject.length(); i++) {
      var ch = subject.charAt(i);
      if (ch < 0x20 || ch > 0x7E) {
        return "=?UTF-8?B?"
            + Base64.getEncoder().encodeToString(subject.getBytes(StandardCharsets.UTF_8))
            + "?=";
      }
    }
    return subject;
  }
}
