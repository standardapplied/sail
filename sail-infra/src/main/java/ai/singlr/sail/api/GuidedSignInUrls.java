/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.net.URI;
import java.util.List;
import java.util.Locale;
import java.util.Optional;
import java.util.regex.Pattern;

/**
 * Extracts and validates allowlisted {@code https://} OAuth sign-in URLs from harness login CLI
 * terminal output (OSC 8 hyperlinks and completed plain lines), preventing MOTD or untrusted link
 * spoofing during guided sign-in (P6).
 */
final class GuidedSignInUrls {

  private static final Pattern OSC8 =
      Pattern.compile("\u001b]8;[^;\u0007\u001b]*;([^\u0007\u001b]+)(?:\u0007|\u001b\\\\)");
  private static final Pattern HTTPS_TOKEN =
      Pattern.compile("https://\\S+", Pattern.CASE_INSENSITIVE);
  private static final String TRAILING_PUNCT = ".,;:!?>]\"'";

  private GuidedSignInUrls() {}

  /**
   * Returns the latest {@code https://} URL whose host matches {@code allowedHosts} exactly,
   * checked first across terminated OSC 8 hyperlinks and then across completed ({@code
   * \n}-terminated) plain lines so a half-written URL is never returned and earlier banner links
   * are superseded by the login prompt's link.
   */
  static Optional<String> extract(String raw, List<String> allowedHosts) {
    if (raw == null || raw.isEmpty() || allowedHosts == null || allowedHosts.isEmpty()) {
      return Optional.empty();
    }
    String found = null;
    var osc = OSC8.matcher(raw);
    while (osc.find()) {
      var candidate = osc.group(1).trim();
      if (isAllowedHttps(candidate, allowedHosts)) {
        found = candidate;
      }
    }
    if (found != null) {
      return Optional.of(found);
    }
    var clean = GuidedSignInParser.stripAnsi(raw);
    var lastNewline = clean.lastIndexOf('\n');
    if (lastNewline < 0) {
      return Optional.empty();
    }
    var matcher = HTTPS_TOKEN.matcher(clean.substring(0, lastNewline));
    while (matcher.find()) {
      var candidate = trimPunctuation(matcher.group());
      if (isAllowedHttps(candidate, allowedHosts)) {
        found = candidate;
      }
    }
    return Optional.ofNullable(found);
  }

  static boolean isAllowedHttps(String candidate, List<String> allowedHosts) {
    if (candidate == null || candidate.isEmpty() || hasDisallowedChar(candidate)) {
      return false;
    }
    URI uri;
    try {
      uri = URI.create(candidate);
    } catch (IllegalArgumentException bad) {
      return false;
    }
    var host = uri.getHost();
    return "https".equalsIgnoreCase(uri.getScheme())
        && uri.getUserInfo() == null
        && uri.getPort() == -1
        && host != null
        && allowedHosts.contains(host.toLowerCase(Locale.ROOT));
  }

  static boolean hasDisallowedControl(String value) {
    for (var i = 0; i < value.length(); i++) {
      var ch = value.charAt(i);
      if (Character.isISOControl(ch)
          || ch == '\u2028'
          || ch == '\u2029'
          || Character.getType(ch) == Character.FORMAT) {
        return true;
      }
    }
    return false;
  }

  private static boolean hasDisallowedChar(String value) {
    for (var i = 0; i < value.length(); i++) {
      var ch = value.charAt(i);
      if (ch <= 0x20 || hasDisallowedControl(String.valueOf(ch))) {
        return true;
      }
    }
    return false;
  }

  private static String trimPunctuation(String token) {
    var end = token.length();
    while (end > 0) {
      var ch = token.charAt(end - 1);
      var unbalancedParen = ch == ')' && token.indexOf('(') < 0;
      if (TRAILING_PUNCT.indexOf(ch) >= 0 || unbalancedParen) {
        end--;
      } else {
        break;
      }
    }
    return token.substring(0, end);
  }
}
