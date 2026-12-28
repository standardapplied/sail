/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.common;

import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Pure-Java deterministic 3-way line merge built on {@link LineDiff}. Merges only when every
 * differing edit hunk between {@code base -> current} and {@code base -> incoming} is either
 * identical or strictly separated by at least one unchanged base line (non-overlapping and
 * non-adjacent); otherwise returns {@link Optional#empty()} so callers refuse with a conflict.
 */
public final class LineMerge {

  private record Edit(int baseStart, int baseEnd, List<String> replacement) {}

  private LineMerge() {}

  /**
   * Attempts a safe 3-way line merge of {@code current} and {@code incoming} against their common
   * ancestor {@code base}, preserving exact line endings verbatim.
   */
  public static Optional<String> merge(String base, String current, String incoming) {
    Objects.requireNonNull(base, "base");
    Objects.requireNonNull(current, "current");
    Objects.requireNonNull(incoming, "incoming");
    if (current.equals(incoming)) {
      return Optional.of(current);
    }
    if (base.equals(current)) {
      return Optional.of(incoming);
    }
    if (base.equals(incoming)) {
      return Optional.of(current);
    }
    var baseLines = splitLinesPreservingEndings(base);
    var currentEdits =
        extractEdits(LineDiff.editScript(baseLines, splitLinesPreservingEndings(current)));
    var incomingEdits =
        extractEdits(LineDiff.editScript(baseLines, splitLinesPreservingEndings(incoming)));
    return mergeEdits(baseLines, currentEdits, incomingEdits);
  }

  private static List<String> splitLinesPreservingEndings(String text) {
    if (text.isEmpty()) {
      return List.of();
    }
    var lines = new ArrayList<String>();
    var start = 0;
    var len = text.length();
    for (var i = 0; i < len; i++) {
      if (text.charAt(i) == '\n') {
        lines.add(text.substring(start, i + 1));
        start = i + 1;
      }
    }
    if (start < len) {
      lines.add(text.substring(start));
    }
    return lines;
  }

  private static List<Edit> extractEdits(List<LineDiff.DiffLine> script) {
    var edits = new ArrayList<Edit>();
    var baseIdx = 0;
    var inEdit = false;
    var editStart = 0;
    var replacement = new ArrayList<String>();
    for (var line : script) {
      switch (line.op()) {
        case CONTEXT -> {
          if (inEdit) {
            edits.add(new Edit(editStart, baseIdx, List.copyOf(replacement)));
            replacement.clear();
            inEdit = false;
          }
          baseIdx++;
        }
        case DELETE -> {
          if (!inEdit) {
            editStart = baseIdx;
            inEdit = true;
          }
          baseIdx++;
        }
        case ADD -> {
          if (!inEdit) {
            editStart = baseIdx;
            inEdit = true;
          }
          replacement.add(line.text());
        }
      }
    }
    if (inEdit) {
      edits.add(new Edit(editStart, baseIdx, List.copyOf(replacement)));
    }
    return edits;
  }

  private static Optional<String> mergeEdits(
      List<String> baseLines, List<Edit> currentEdits, List<Edit> incomingEdits) {
    var out = new StringBuilder();
    var cursor = 0;
    var i = 0;
    var j = 0;
    while (i < currentEdits.size() && j < incomingEdits.size()) {
      var curEdit = currentEdits.get(i);
      var incEdit = incomingEdits.get(j);
      if (curEdit.equals(incEdit)) {
        cursor = appendEdit(out, baseLines, cursor, curEdit);
        i++;
        j++;
      } else if (curEdit.baseEnd() < incEdit.baseStart()) {
        cursor = appendEdit(out, baseLines, cursor, curEdit);
        i++;
      } else if (incEdit.baseEnd() < curEdit.baseStart()) {
        cursor = appendEdit(out, baseLines, cursor, incEdit);
        j++;
      } else {
        return Optional.empty();
      }
    }
    while (i < currentEdits.size()) {
      cursor = appendEdit(out, baseLines, cursor, currentEdits.get(i++));
    }
    while (j < incomingEdits.size()) {
      cursor = appendEdit(out, baseLines, cursor, incomingEdits.get(j++));
    }
    for (var k = cursor; k < baseLines.size(); k++) {
      out.append(baseLines.get(k));
    }
    return Optional.of(out.toString());
  }

  private static int appendEdit(StringBuilder out, List<String> baseLines, int cursor, Edit edit) {
    for (var k = cursor; k < edit.baseStart(); k++) {
      out.append(baseLines.get(k));
    }
    for (var line : edit.replacement()) {
      out.append(line);
    }
    return edit.baseEnd();
  }
}
