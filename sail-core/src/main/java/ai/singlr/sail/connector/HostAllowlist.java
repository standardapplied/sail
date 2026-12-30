/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Strings;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Pattern;

/** Strict public DNS host allowlist validator and matcher for {@code http_api} connectors. */
final class HostAllowlist {

  private static final int MAX_ALLOWED_HOSTS = 32;
  static final String REMEDY =
      "Use bare public hostnames or *.domain patterns (for example, 'api.github.com' or"
          + " '*.example.com'), without https:// or paths.";
  private static final Pattern HOST_LABEL = Pattern.compile("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?");
  private static final Pattern IPV4_LITERAL = Pattern.compile("\\d+(?:\\.\\d+){3}");

  private HostAllowlist() {}

  static List<String> validate(Object raw) {
    return FieldsRefused.naming(
        "config.allowed_hosts",
        REMEDY,
        () -> {
          if (!(raw instanceof List<?> list) || list.isEmpty()) {
            throw new IllegalArgumentException(
                "config.allowed_hosts must be a non-empty list of host patterns.");
          }
          if (list.size() > MAX_ALLOWED_HOSTS) {
            throw new IllegalArgumentException(
                "config.allowed_hosts may contain at most " + MAX_ALLOWED_HOSTS + " entries.");
          }
          var unique = new LinkedHashSet<String>();
          for (var item : list) {
            if (!(item instanceof String text)) {
              throw new IllegalArgumentException(
                  "Each config.allowed_hosts entry must be a string.");
            }
            unique.add(validatePattern(text));
          }
          return new ArrayList<>(unique);
        });
  }

  static List<String> fromConfig(Map<String, Object> config) {
    if (!(config.get("allowed_hosts") instanceof List<?> list)) {
      return List.of();
    }
    var out = new ArrayList<String>(list.size());
    for (var item : list) {
      if (item instanceof String text && !text.isBlank()) {
        out.add(text);
      }
    }
    return out;
  }

  static boolean matches(String host, List<String> allowedHosts) {
    if (Strings.isBlank(host) || allowedHosts == null || allowedHosts.isEmpty()) {
      return false;
    }
    var normalized = stripTrailingDots(host.trim().toLowerCase(Locale.ROOT));
    if (normalized.isEmpty()) {
      return false;
    }
    for (var pattern : allowedHosts) {
      if (pattern.startsWith("*.")) {
        var suffix = pattern.substring(1);
        if (normalized.length() > suffix.length() && normalized.endsWith(suffix)) {
          return true;
        }
      } else if (normalized.equals(pattern)) {
        return true;
      }
    }
    return false;
  }

  private static String validatePattern(String raw) {
    var pattern =
        Strings.requireNonBlank(raw, "config.allowed_hosts entry").toLowerCase(Locale.ROOT);
    ConnectorValidator.requireNoControlChars(pattern, "config.allowed_hosts entry");
    if (hasHostDelimiters(pattern)) {
      throw new IllegalArgumentException(
          "allowed_hosts entry '" + raw + "' must be a bare host or *.domain pattern.");
    }
    var wildcard = pattern.startsWith("*.");
    var host = stripTrailingDots(wildcard ? pattern.substring(2) : pattern);
    if (host.isEmpty() || host.contains("*") || isLocalOrIp(host)) {
      throw new IllegalArgumentException(
          "allowed_hosts entry '" + raw + "' must be a public DNS host name, not local or IP.");
    }
    validateLabels(host, raw);
    return wildcard ? "*." + host : host;
  }

  private static boolean hasHostDelimiters(String pattern) {
    return pattern.contains("://")
        || pattern.contains("/")
        || pattern.contains(":")
        || pattern.contains("@")
        || pattern.contains("?");
  }

  private static boolean isLocalOrIp(String host) {
    return host.equals("localhost")
        || host.endsWith(".localhost")
        || host.endsWith(".local")
        || host.endsWith(".internal")
        || IPV4_LITERAL.matcher(host).matches();
  }

  private static void validateLabels(String host, String raw) {
    var labels = host.split("\\.", -1);
    if (labels.length < 2) {
      throw new IllegalArgumentException(
          "allowed_hosts entry '" + raw + "' must include at least two domain labels.");
    }
    for (var label : labels) {
      if (!HOST_LABEL.matcher(label).matches()) {
        throw new IllegalArgumentException(
            "allowed_hosts entry '" + raw + "' contains an invalid DNS label.");
      }
    }
  }

  private static String stripTrailingDots(String host) {
    var end = host.length();
    while (end > 0 && host.charAt(end - 1) == '.') {
      end--;
    }
    return host.substring(0, end);
  }
}
