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

/**
 * Spreadsheet range/grid, relative upload path, and bounded inline upload validators for OAuth
 * connector providers.
 */
final class ConnectorContentArgs {

  private static final int MAX_GRID_ROWS = 1_000;
  private static final int MAX_GRID_COLS = 100;

  private ConnectorContentArgs() {}

  static String requireSpreadsheetRange(Map<String, Object> args, String key) {
    var val = ConnectorArgs.requireSingleLine(args, key, 128);
    if (".".equals(val)
        || "..".equals(val)
        || val.contains("..")
        || val.indexOf('?') >= 0
        || val.indexOf('#') >= 0
        || val.indexOf('/') >= 0
        || val.indexOf('\\') >= 0) {
      throw new IllegalArgumentException("Invalid spreadsheet range in '" + key + "'.");
    }
    return val;
  }

  static List<List<Object>> requireGridValues(
      Map<String, Object> args, String key, boolean requireRectangular) {
    if (args == null || !(args.get(key) instanceof List<?> rows) || rows.isEmpty()) {
      throw new IllegalArgumentException(
          "Argument '" + key + "' must be a non-empty 2D array of cell values.");
    }
    if (rows.size() > MAX_GRID_ROWS) {
      throw new IllegalArgumentException(
          "Argument '" + key + "' exceeds maximum of " + MAX_GRID_ROWS + " rows.");
    }
    var out = new ArrayList<List<Object>>(rows.size());
    var expectedCols = -1;
    for (var rowObj : rows) {
      if (!(rowObj instanceof List<?> cols)) {
        throw new IllegalArgumentException("Every row in '" + key + "' must be an array.");
      }
      if (cols.size() > MAX_GRID_COLS) {
        throw new IllegalArgumentException(
            "Row in '" + key + "' exceeds maximum of " + MAX_GRID_COLS + " columns.");
      }
      if (requireRectangular) {
        if (cols.isEmpty()) {
          throw new IllegalArgumentException("Rows in '" + key + "' must not be empty.");
        }
        if (expectedCols < 0) {
          expectedCols = cols.size();
        } else if (cols.size() != expectedCols) {
          throw new IllegalArgumentException(
              "Argument '" + key + "' must be rectangular (every row must have equal length).");
        }
      }
      var rowOut = new ArrayList<Object>(cols.size());
      for (var cell : cols) {
        rowOut.add(validateCell(cell));
      }
      out.add(rowOut);
    }
    return out;
  }

  static String requireRelativePath(Map<String, Object> args, String key) {
    var val = ConnectorArgs.requireSingleLine(args, key, 256);
    if (val.startsWith("/") || val.endsWith("/") || val.contains("\\")) {
      throw new IllegalArgumentException(
          "Argument '" + key + "' must be a relative forward-slash path.");
    }
    for (var seg : val.split("/", -1)) {
      if (seg.isEmpty()
          || ".".equals(seg)
          || "..".equals(seg)
          || seg.indexOf('?') >= 0
          || seg.indexOf('#') >= 0
          || seg.indexOf(':') >= 0) {
        throw new IllegalArgumentException("Invalid path segment in '" + key + "': " + seg);
      }
    }
    return val;
  }

  static boolean hasInlineUploadPayload(Map<String, Object> args) {
    return args != null && (args.get("content") != null || args.get("content_base64") != null);
  }

  static void validateUploadPayloadOrStream(Map<String, Object> args) {
    if (OAuthCallContext.hasActiveUploadSource()) {
      if (hasInlineUploadPayload(args)) {
        throw new IllegalArgumentException(
            "Do not combine inline 'content'/'content_base64' with a streamed file/artifact upload.");
      }
      return;
    }
    requireUploadBytes(args);
  }

  static byte[] requireUploadBytes(Map<String, Object> args) {
    var hasText = args != null && args.get("content") != null;
    var hasB64 = args != null && args.get("content_base64") != null;
    if (hasText == hasB64) {
      throw new IllegalArgumentException(
          "Provide exactly one of 'content' (UTF-8 text) or 'content_base64'.");
    }
    byte[] bytes;
    if (hasText) {
      var text =
          ConnectorArgs.requireString(args, "content", ConnectorArgs.MAX_INLINE_UPLOAD_BYTES);
      bytes = text.getBytes(StandardCharsets.UTF_8);
    } else {
      var b64 =
          ConnectorArgs.requireSingleLine(
              args, "content_base64", ConnectorArgs.MAX_INLINE_UPLOAD_BYTES * 2);
      try {
        bytes = Base64.getDecoder().decode(b64);
      } catch (IllegalArgumentException bad) {
        throw new IllegalArgumentException("Argument 'content_base64' is not valid Base64.", bad);
      }
    }
    if (bytes.length > ConnectorArgs.MAX_INLINE_UPLOAD_BYTES) {
      throw new IllegalArgumentException(
          "Upload payload exceeds inline maximum of "
              + ConnectorArgs.MAX_INLINE_UPLOAD_BYTES
              + " bytes.");
    }
    return bytes;
  }

  private static Object validateCell(Object cell) {
    if (cell == null || cell instanceof Number || cell instanceof Boolean) {
      return cell;
    }
    if (cell instanceof String s) {
      if (s.indexOf('\0') >= 0) {
        throw new IllegalArgumentException("Cell value contains NUL byte.");
      }
      return s;
    }
    throw new IllegalArgumentException(
        "Spreadsheet cell values must be string, number, boolean, or null.");
  }
}
