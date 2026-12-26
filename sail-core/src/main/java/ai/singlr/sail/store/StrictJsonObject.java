/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/**
 * Zero-dependency strict RFC-8259 JSON object validator for JSONL knowledge lines. Rejects YAML
 * syntax, anchors, barewords, non-object top-level values (arrays, scalars), unescaped control
 * characters, and trailing garbage.
 */
final class StrictJsonObject {

  private static final int MAX_DEPTH = 64;

  private final String s;
  private final int len;
  private int pos;

  private StrictJsonObject(String s) {
    this.s = s;
    this.len = s.length();
  }

  static void requireObject(String line) {
    if (line == null) {
      throw invalid();
    }
    var parser = new StrictJsonObject(line);
    parser.skipWs();
    if (parser.pos >= parser.len || parser.s.charAt(parser.pos) != '{') {
      throw invalid();
    }
    parser.parseObject(0);
    parser.skipWs();
    if (parser.pos != parser.len) {
      throw invalid();
    }
  }

  private void parseValue(int depth) {
    if (depth > MAX_DEPTH) {
      throw new IllegalArgumentException("JSON object nesting exceeds maximum depth.");
    }
    skipWs();
    if (pos >= len) {
      throw invalid();
    }
    var ch = s.charAt(pos);
    switch (ch) {
      case '{' -> parseObject(depth + 1);
      case '[' -> parseArray(depth + 1);
      case '"' -> parseString();
      case 't' -> expectLiteral("true");
      case 'f' -> expectLiteral("false");
      case 'n' -> expectLiteral("null");
      default -> {
        if (ch == '-' || (ch >= '0' && ch <= '9')) {
          parseNumber();
        } else {
          throw invalid();
        }
      }
    }
  }

  private void parseObject(int depth) {
    pos++; // '{'
    skipWs();
    if (pos < len && s.charAt(pos) == '}') {
      pos++;
      return;
    }
    while (true) {
      skipWs();
      if (pos >= len || s.charAt(pos) != '"') {
        throw invalid();
      }
      parseString();
      skipWs();
      if (pos >= len || s.charAt(pos) != ':') {
        throw invalid();
      }
      pos++;
      parseValue(depth);
      skipWs();
      if (pos >= len) {
        throw invalid();
      }
      var next = s.charAt(pos++);
      if (next == '}') {
        return;
      }
      if (next != ',') {
        throw invalid();
      }
    }
  }

  private void parseArray(int depth) {
    pos++; // '['
    skipWs();
    if (pos < len && s.charAt(pos) == ']') {
      pos++;
      return;
    }
    while (true) {
      parseValue(depth);
      skipWs();
      if (pos >= len) {
        throw invalid();
      }
      var next = s.charAt(pos++);
      if (next == ']') {
        return;
      }
      if (next != ',') {
        throw invalid();
      }
    }
  }

  private void parseString() {
    pos++; // opening '"'
    while (pos < len) {
      var ch = s.charAt(pos++);
      if (ch == '"') {
        return;
      }
      if (ch < 0x20) {
        throw invalid();
      }
      if (ch == '\\') {
        parseEscape();
      }
    }
    throw invalid();
  }

  private void parseEscape() {
    if (pos >= len) {
      throw invalid();
    }
    var esc = s.charAt(pos++);
    if (esc == '"'
        || esc == '\\'
        || esc == '/'
        || esc == 'b'
        || esc == 'f'
        || esc == 'n'
        || esc == 'r'
        || esc == 't') {
      return;
    }
    if (esc != 'u' || pos + 4 > len) {
      throw invalid();
    }
    for (var i = 0; i < 4; i++) {
      var h = s.charAt(pos++);
      var hex = (h >= '0' && h <= '9') || (h >= 'a' && h <= 'f') || (h >= 'A' && h <= 'F');
      if (!hex) {
        throw invalid();
      }
    }
  }

  private void parseNumber() {
    if (s.charAt(pos) == '-') {
      pos++;
    }
    if (pos >= len) {
      throw invalid();
    }
    var first = s.charAt(pos++);
    if (first == '0') {
      if (pos < len && s.charAt(pos) >= '0' && s.charAt(pos) <= '9') {
        throw invalid();
      }
    } else if (first >= '1' && first <= '9') {
      while (pos < len && s.charAt(pos) >= '0' && s.charAt(pos) <= '9') {
        pos++;
      }
    } else {
      throw invalid();
    }
    if (pos < len && s.charAt(pos) == '.') {
      pos++;
      requireDigits();
    }
    if (pos < len && (s.charAt(pos) == 'e' || s.charAt(pos) == 'E')) {
      pos++;
      if (pos < len && (s.charAt(pos) == '+' || s.charAt(pos) == '-')) {
        pos++;
      }
      requireDigits();
    }
  }

  private void requireDigits() {
    var start = pos;
    while (pos < len && s.charAt(pos) >= '0' && s.charAt(pos) <= '9') {
      pos++;
    }
    if (pos == start) {
      throw invalid();
    }
  }

  private void expectLiteral(String literal) {
    if (!s.startsWith(literal, pos)) {
      throw invalid();
    }
    pos += literal.length();
  }

  private void skipWs() {
    while (pos < len) {
      var ch = s.charAt(pos);
      if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
        pos++;
      } else {
        break;
      }
    }
  }

  private static IllegalArgumentException invalid() {
    return new IllegalArgumentException(
        "JSONL append requires each non-blank line to be a valid JSON object.");
  }
}
