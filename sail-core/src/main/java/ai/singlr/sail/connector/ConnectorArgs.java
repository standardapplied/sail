/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.time.OffsetDateTime;
import java.time.format.DateTimeParseException;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * Shared fail-closed scalar, identifier, SharePoint site-id, timestamp, and URL/OData/Drive-query
 * argument validators used by first-class OAuth connector providers.
 */
final class ConnectorArgs {

  static final int MAX_TEXT_BODY = 40 * 1024;
  static final int MAX_INLINE_UPLOAD_BYTES = 40 * 1024;
  private static final int MAX_ID_LEN = 512;
  private static final Pattern SAFE_ID = Pattern.compile("[A-Za-z0-9._:@!=+-]{1,512}");
  private static final Pattern SAFE_SITE_ID = Pattern.compile("[A-Za-z0-9._,-]{1,512}");

  private ConnectorArgs() {}

  static String requireString(Map<String, Object> args, String key, int maxLen) {
    var val = optionalString(args, key, maxLen);
    if (val == null) {
      throw new IllegalArgumentException("Argument '" + key + "' is required.");
    }
    return val;
  }

  static String optionalString(Map<String, Object> args, String key, int maxLen) {
    if (args == null || !args.containsKey(key) || args.get(key) == null) {
      return null;
    }
    if (!(args.get(key) instanceof String s)) {
      throw new IllegalArgumentException("Argument '" + key + "' must be a string.");
    }
    var trimmed = s.trim();
    if (trimmed.isEmpty()) {
      return null;
    }
    if (trimmed.indexOf('\0') >= 0) {
      throw new IllegalArgumentException("Argument '" + key + "' contains invalid NUL bytes.");
    }
    if (trimmed.length() > maxLen) {
      throw new IllegalArgumentException(
          "Argument '" + key + "' exceeds maximum length of " + maxLen + " characters.");
    }
    return trimmed;
  }

  static String requireSingleLine(Map<String, Object> args, String key, int maxLen) {
    var val = requireString(args, key, maxLen);
    rejectLineBreaks(key, val);
    return val;
  }

  static String optionalSingleLine(Map<String, Object> args, String key, int maxLen) {
    var val = optionalString(args, key, maxLen);
    if (val != null) {
      rejectLineBreaks(key, val);
    }
    return val;
  }

  static String requireId(Map<String, Object> args, String key) {
    return validateId(key, requireString(args, key, MAX_ID_LEN));
  }

  static String optionalId(Map<String, Object> args, String key, String defaultValue) {
    var val = optionalString(args, key, MAX_ID_LEN);
    return val == null ? defaultValue : validateId(key, val);
  }

  /**
   * Validates Microsoft Graph SharePoint site IDs including composite comma-delimited IDs such as
   * {@code contoso.sharepoint.com,<site-collection-guid>,<site-guid>} and {@code root}.
   */
  static String optionalSiteId(Map<String, Object> args, String key) {
    var val = optionalString(args, key, MAX_ID_LEN);
    if (val == null) {
      return null;
    }
    if (!SAFE_SITE_ID.matcher(val).matches()
        || ".".equals(val)
        || val.contains("..")
        || val.startsWith(",")
        || val.endsWith(",")
        || val.contains(",,")) {
      throw new IllegalArgumentException("Invalid SharePoint site_id in '" + key + "'.");
    }
    return val;
  }

  static int optionalInt(Map<String, Object> args, String key, int min, int max, int defaultValue) {
    if (args == null || !args.containsKey(key) || args.get(key) == null) {
      return defaultValue;
    }
    var raw = args.get(key);
    long parsed;
    if (raw instanceof Integer
        || raw instanceof Long
        || raw instanceof Short
        || raw instanceof Byte) {
      parsed = ((Number) raw).longValue();
    } else if (raw instanceof Double d) {
      if (!Double.isFinite(d) || d != Math.rint(d) || d < min || d > max) {
        throw new IllegalArgumentException("Argument '" + key + "' must be an integer.");
      }
      parsed = d.longValue();
    } else {
      throw new IllegalArgumentException("Argument '" + key + "' must be an integer.");
    }
    if (parsed < min || parsed > max) {
      throw new IllegalArgumentException(
          "Argument '" + key + "' must be between " + min + " and " + max + ".");
    }
    return (int) parsed;
  }

  static String requireIsoTimestamp(Map<String, Object> args, String key) {
    return parseIsoTimestamp(key, requireSingleLine(args, key, 64));
  }

  static String optionalIsoTimestamp(Map<String, Object> args, String key) {
    var raw = optionalSingleLine(args, key, 64);
    return raw == null ? null : parseIsoTimestamp(key, raw);
  }

  static String validateId(String key, String value) {
    if (value == null
        || !SAFE_ID.matcher(value).matches()
        || ".".equals(value)
        || value.contains("..")) {
      throw new IllegalArgumentException("Invalid identifier in '" + key + "'.");
    }
    return value;
  }

  /** Encodes a URI path segment per RFC 3986 (spaces as {@code %20}, never {@code +}). */
  static String encodePathSegment(String value) {
    return URLEncoder.encode(value, StandardCharsets.UTF_8).replace("+", "%20");
  }

  /** Encodes a URI query parameter value cleanly. */
  static String encodeQuery(String value) {
    return URLEncoder.encode(value, StandardCharsets.UTF_8);
  }

  /** Escapes single quotes and backslashes for Google Drive v3 {@code q} literals. */
  static String escapeDriveQueryLiteral(String value) {
    return value.replace("\\", "\\\\").replace("'", "\\'");
  }

  /** Escapes single quotes for OData function literals and rejects unsafe control chars. */
  static String escapeODataLiteral(String value) {
    rejectLineBreaks("odata", value);
    return value.replace("'", "''");
  }

  static void rejectLineBreaks(String key, String value) {
    for (var i = 0; i < value.length(); i++) {
      if (isUnsafeControlOrBidi(value.charAt(i))) {
        throw new IllegalArgumentException("Argument '" + key + "' contains control characters.");
      }
    }
  }

  static boolean isUnsafeControlOrBidi(char ch) {
    return ch < 0x20
        || ch == 0x7F
        || (ch >= 0x80 && ch <= 0x9F)
        || ch == 0x061C
        || ch == 0x200E
        || ch == 0x200F
        || (ch >= 0x200B && ch <= 0x200D)
        || ch == 0x2028
        || ch == 0x2029
        || (ch >= 0x202A && ch <= 0x202E)
        || (ch >= 0x2066 && ch <= 0x2069)
        || ch == 0xFEFF;
  }

  private static String parseIsoTimestamp(String key, String raw) {
    try {
      return OffsetDateTime.parse(raw).toInstant().toString();
    } catch (DateTimeParseException bad) {
      throw new IllegalArgumentException(
          "Argument '" + key + "' must be an ISO-8601 timestamp with offset or Z.", bad);
    }
  }
}
