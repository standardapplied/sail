/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.ArrayList;
import java.util.List;

/** Type-aware atomic append logic for Markdown/text, JSONL, and CSV/TSV knowledge files. */
public final class KnowledgeAppendOps {

  /** Result of an atomic append operation. */
  public record AppendResult(String content, int appendedLines, int skippedDuplicates) {}

  private KnowledgeAppendOps() {}

  /**
   * Parses a raw JSON/YAML wire {@code rows} value into an immutable list of string rows, shared by
   * HTTP and agent-action callers.
   */
  public static List<List<String>> parseRows(Object raw) {
    if (raw == null) {
      return null;
    }
    if (!(raw instanceof List<?> outer)) {
      throw new IllegalArgumentException("Field 'rows' must be an array of string arrays.");
    }
    var rows = new ArrayList<List<String>>(outer.size());
    for (var item : outer) {
      if (!(item instanceof List<?> inner)) {
        throw new IllegalArgumentException("Each item in 'rows' must be an array of strings.");
      }
      var row = new ArrayList<String>(inner.size());
      for (var cell : inner) {
        row.add(cell == null ? "" : cell.toString());
      }
      rows.add(List.copyOf(row));
    }
    return List.copyOf(rows);
  }

  /**
   * Appends text or structured CSV/TSV rows with header validation, RFC-4180 parsing, strict
   * RFC-8259 JSONL object validation, and optional ID deduplication.
   */
  public static AppendResult append(
      String path, String current, String text, List<List<String>> rows, String idColumn) {
    var ext = KnowledgePath.extensionOf(path);
    var hasRows = rows != null && !rows.isEmpty();
    var hasText = text != null && !text.isEmpty();
    if (hasRows && hasText) {
      throw new IllegalArgumentException("Provide either text or rows for append, not both.");
    }
    if (".csv".equals(ext) || ".tsv".equals(ext)) {
      if (!hasRows && !hasText) {
        throw new IllegalArgumentException("text or rows must be provided for append.");
      }
      var delimiter = ".tsv".equals(ext) ? '\t' : ',';
      var existingRows = DelimitedRows.parseAll(current == null ? "" : current, delimiter);
      var toAppend = hasRows ? rows : DelimitedRows.parseAll(text, delimiter);
      if (toAppend.isEmpty()) {
        throw new IllegalArgumentException("At least one delimited row must be provided.");
      }
      return DelimitedRows.append(current, toAppend, idColumn, existingRows, delimiter);
    }
    if (hasRows) {
      throw new IllegalArgumentException("rows is only supported for .csv and .tsv files.");
    }
    if (!hasText) {
      throw new IllegalArgumentException("text or rows must be provided for append.");
    }
    if (".jsonl".equals(ext)) {
      validateJsonLines(text);
    }
    var base = current == null ? "" : current;
    var sep = !base.isEmpty() && !base.endsWith("\n") ? "\n" : "";
    var normalized = text.endsWith("\n") ? text : text + "\n";
    var next = base + sep + normalized;
    KnowledgeTextOps.validateUtf8(next);
    return new AppendResult(next, KnowledgeTextOps.countLines(normalized), 0);
  }

  private static void validateJsonLines(String text) {
    var sawAny = false;
    for (var line : KnowledgeTextOps.splitLines(text)) {
      if (line.isBlank()) {
        continue;
      }
      sawAny = true;
      StrictJsonObject.requireObject(line);
    }
    if (!sawAny) {
      throw new IllegalArgumentException(
          "JSONL append requires at least one non-blank JSON object line.");
    }
  }
}
