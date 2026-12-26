/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.ArrayList;
import java.util.List;

/**
 * Character-level RFC-4180 CSV/TSV parser supporting quoted multiline cells and strictly rejecting
 * unclosed quotes and trailing non-delimiter characters after a closing quote.
 */
final class DelimitedParser {

  private final String s;
  private final int len;
  private final char delimiter;
  private int pos;

  private DelimitedParser(String s, char delimiter) {
    this.s = s;
    this.len = s.length();
    this.delimiter = delimiter;
  }

  static List<List<String>> parseAll(String content, char delimiter) {
    if (content == null || content.isEmpty()) {
      return List.of();
    }
    var parser = new DelimitedParser(content, delimiter);
    var rows = new ArrayList<List<String>>();
    while (parser.pos < parser.len) {
      rows.add(parser.nextRow());
    }
    return List.copyOf(rows);
  }

  private List<String> nextRow() {
    var row = new ArrayList<String>();
    while (true) {
      row.add(nextField());
      if (pos >= len) {
        return List.copyOf(row);
      }
      var ch = s.charAt(pos);
      if (ch == delimiter) {
        pos++;
        continue;
      }
      if (ch == '\r' && pos + 1 < len && s.charAt(pos + 1) == '\n') {
        pos += 2;
        return List.copyOf(row);
      }
      if (ch == '\n' || ch == '\r') {
        pos++;
        return List.copyOf(row);
      }
      throw new IllegalArgumentException(
          "Unexpected character after quoted field at offset " + pos + ".");
    }
  }

  private String nextField() {
    if (pos < len && s.charAt(pos) == '"') {
      return nextQuotedField();
    }
    var start = pos;
    while (pos < len) {
      var ch = s.charAt(pos);
      if (ch == delimiter || ch == '\n' || ch == '\r') {
        break;
      }
      if (ch == '"') {
        throw new IllegalArgumentException(
            "Unescaped quote inside unquoted field at offset " + pos + ".");
      }
      pos++;
    }
    return s.substring(start, pos);
  }

  private String nextQuotedField() {
    pos++; // opening '"'
    var cell = new StringBuilder();
    while (pos < len) {
      var ch = s.charAt(pos++);
      if (ch == '"') {
        if (pos < len && s.charAt(pos) == '"') {
          cell.append('"');
          pos++;
          continue;
        }
        if (pos < len
            && s.charAt(pos) != delimiter
            && s.charAt(pos) != '\n'
            && s.charAt(pos) != '\r') {
          throw new IllegalArgumentException(
              "Trailing characters after closing quote at offset " + pos + ".");
        }
        return cell.toString();
      }
      cell.append(ch);
    }
    throw new IllegalArgumentException("Unclosed quoted field in delimited data.");
  }
}
