/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.LinkedHashSet;
import java.util.List;

/** RFC-4180 CSV/TSV formatting and idempotent row-appending for knowledge tables. */
final class DelimitedRows {

  private DelimitedRows() {}

  static List<List<String>> parseAll(String content, char delimiter) {
    return DelimitedParser.parseAll(content, delimiter);
  }

  static KnowledgeAppendOps.AppendResult append(
      String current,
      List<List<String>> rows,
      String idColumn,
      List<List<String>> existingRows,
      char delimiter) {
    var header = existingRows.isEmpty() ? null : existingRows.getFirst();
    var idIndex = resolveIdColumn(header, idColumn);
    var existingIds = collectExistingIds(existingRows, idIndex);
    var appended = new StringBuilder();
    var appendedCount = 0;
    var skipped = 0;
    for (var row : rows) {
      validateRow(row, header);
      if (header == null) {
        header = row;
        idIndex = resolveIdColumn(header, idColumn);
        appended.append(format(row, delimiter)).append('\n');
        appendedCount++;
        continue;
      }
      if (idIndex >= 0 && isDuplicate(row.get(idIndex), existingIds)) {
        skipped++;
        continue;
      }
      appended.append(format(row, delimiter)).append('\n');
      appendedCount++;
    }
    if (appendedCount == 0) {
      return new KnowledgeAppendOps.AppendResult(current == null ? "" : current, 0, skipped);
    }
    var base = current == null ? "" : current;
    var sep = !base.isEmpty() && !base.endsWith("\n") ? "\n" : "";
    var next = base + sep + appended;
    KnowledgeTextOps.validateUtf8(next);
    return new KnowledgeAppendOps.AppendResult(next, appendedCount, skipped);
  }

  private static int resolveIdColumn(List<String> header, String idColumn) {
    if (header == null || idColumn == null || idColumn.isBlank()) {
      return -1;
    }
    var idx = header.indexOf(idColumn.trim());
    if (idx < 0) {
      throw new IllegalArgumentException("id_column '" + idColumn + "' not found in header.");
    }
    return idx;
  }

  private static LinkedHashSet<String> collectExistingIds(
      List<List<String>> existingRows, int idIndex) {
    var ids = new LinkedHashSet<String>();
    if (idIndex < 0) {
      return ids;
    }
    for (var i = 1; i < existingRows.size(); i++) {
      var cols = existingRows.get(i);
      if (idIndex < cols.size() && !cols.get(idIndex).isEmpty()) {
        ids.add(cols.get(idIndex));
      }
    }
    return ids;
  }

  private static void validateRow(List<String> row, List<String> header) {
    if (row == null || row.isEmpty()) {
      throw new IllegalArgumentException("Each appended row must have at least one column.");
    }
    if (header != null && row.size() != header.size()) {
      throw new IllegalArgumentException(
          "Appended row has " + row.size() + " columns; expected " + header.size() + ".");
    }
  }

  private static boolean isDuplicate(String rawKey, LinkedHashSet<String> existingIds) {
    var key = rawKey == null ? "" : rawKey;
    return !key.isEmpty() && !existingIds.add(key);
  }

  static String format(List<String> row, char delimiter) {
    var sb = new StringBuilder();
    for (var i = 0; i < row.size(); i++) {
      if (i > 0) {
        sb.append(delimiter);
      }
      var val = row.get(i) == null ? "" : row.get(i);
      if (val.indexOf(delimiter) >= 0
          || val.indexOf('"') >= 0
          || val.indexOf('\n') >= 0
          || val.indexOf('\r') >= 0) {
        sb.append('"').append(val.replace("\"", "\"\"")).append('"');
      } else {
        sb.append(val);
      }
    }
    return sb.toString();
  }
}
