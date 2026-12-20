/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collection;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;

/**
 * Defense-in-depth host-side scrubber removing opaque connector secrets (raw, URL-encoded, Base64,
 * Base64URL, and reversed encodings) from outbound tool responses and error messages before they
 * cross back into an agent sandbox.
 */
public final class SecretScrubber {

  public static final String REDACTED = "[REDACTED]";
  private static final int MIN_SECRET_LENGTH = 6;

  private SecretScrubber() {}

  /** Scrubs every secret variant in {@code secrets} from {@code text}. */
  public static String scrub(String text, Collection<String> secrets) {
    if (text == null || text.isEmpty() || secrets == null || secrets.isEmpty()) {
      return text;
    }
    var variants = expandVariants(secrets);
    var cleaned = text;
    for (var variant : variants) {
      if (cleaned.contains(variant)) {
        cleaned = cleaned.replace(variant, REDACTED);
      }
    }
    return cleaned;
  }

  /** Recursively scrubs strings inside maps and lists before returning data to a sandbox. */
  public static Object scrubObject(Object value, Collection<String> secrets) {
    if (value == null || secrets == null || secrets.isEmpty()) {
      return value;
    }
    var variants = expandVariants(secrets);
    if (variants.isEmpty()) {
      return value;
    }
    return scrubWithVariants(value, variants);
  }

  private static Object scrubWithVariants(Object value, List<String> variants) {
    if (value instanceof String text) {
      var cleaned = text;
      for (var variant : variants) {
        if (cleaned.contains(variant)) {
          cleaned = cleaned.replace(variant, REDACTED);
        }
      }
      return cleaned;
    }
    if (value instanceof Map<?, ?> map) {
      var copy = new LinkedHashMap<Object, Object>(map.size());
      for (var entry : map.entrySet()) {
        copy.put(
            scrubWithVariants(entry.getKey(), variants),
            scrubWithVariants(entry.getValue(), variants));
      }
      return copy;
    }
    if (value instanceof List<?> list) {
      var copy = new ArrayList<Object>(list.size());
      for (var item : list) {
        copy.add(scrubWithVariants(item, variants));
      }
      return copy;
    }
    return value;
  }

  private static List<String> expandVariants(Collection<String> secrets) {
    var set = new LinkedHashSet<String>();
    for (var raw : secrets) {
      if (raw == null || raw.length() < MIN_SECRET_LENGTH) {
        continue;
      }
      addVariants(set, raw);
      var trimmed = raw.trim();
      if (trimmed.length() >= MIN_SECRET_LENGTH && !trimmed.equals(raw)) {
        addVariants(set, trimmed);
      }
    }
    var list = new ArrayList<>(set);
    list.sort(Comparator.comparingInt(String::length).reversed());
    return list;
  }

  private static void addVariants(LinkedHashSet<String> out, String secret) {
    out.add(secret);
    var encoded = URLEncoder.encode(secret, StandardCharsets.UTF_8);
    if (encoded.length() >= MIN_SECRET_LENGTH) {
      out.add(encoded);
      out.add(encoded.toLowerCase(java.util.Locale.ROOT));
      out.add(encoded.replace("+", "%20"));
      out.add(encoded.replace("+", "%20").toLowerCase(java.util.Locale.ROOT));
    }
    var jsonEscaped = secret.replace("\\", "\\\\").replace("\"", "\\\"").replace("/", "\\/");
    if (!jsonEscaped.equals(secret)) {
      out.add(jsonEscaped);
    }
    var bytes = secret.getBytes(StandardCharsets.UTF_8);
    out.add(Base64.getEncoder().encodeToString(bytes));
    out.add(Base64.getEncoder().withoutPadding().encodeToString(bytes));
    out.add(Base64.getUrlEncoder().encodeToString(bytes));
    out.add(Base64.getUrlEncoder().withoutPadding().encodeToString(bytes));
    out.add(new StringBuilder(secret).reverse().toString());
  }
}
