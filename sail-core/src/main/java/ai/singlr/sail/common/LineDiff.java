/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.common;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * Pure-Java line diff producing structured hunks and standard unified diff text with zero external
 * processes. Uses Myers shortest-edit-script on trimmed inner ranges with a bounded edit-distance
 * fallback so pathological inputs stay fast and bounded in memory.
 */
public final class LineDiff {

  private static final int CONTEXT_LINES = 3;
  private static final int MAX_EDIT_DISTANCE = 1024;
  private static final int BINARY_PROBE_BYTES = 8192;

  public enum Op {
    CONTEXT("context", ' '),
    ADD("add", '+'),
    DELETE("delete", '-');

    private final String wire;
    private final char prefix;

    Op(String wire, char prefix) {
      this.wire = wire;
      this.prefix = prefix;
    }

    public String wire() {
      return wire;
    }

    public char prefix() {
      return prefix;
    }
  }

  public record DiffLine(Op op, String text, Integer oldLine, Integer newLine) {}

  public record Hunk(int oldStart, int oldCount, int newStart, int newCount, List<DiffLine> lines) {
    public Hunk {
      lines = List.copyOf(lines);
    }
  }

  public record Result(
      List<Hunk> hunks, String unified, int additions, int deletions, boolean changed) {
    public Result {
      hunks = List.copyOf(hunks);
    }
  }

  private LineDiff() {}

  /** Whether {@code bytes} looks binary (contains a NUL byte in its first 8 KiB). */
  public static boolean isBinary(byte[] bytes) {
    var limit = Math.min(bytes.length, BINARY_PROBE_BYTES);
    for (var i = 0; i < limit; i++) {
      if (bytes[i] == 0) {
        return true;
      }
    }
    return false;
  }

  /** Computes structured hunks and unified diff between {@code before} and {@code after}. */
  public static Result diff(String path, String before, String after) {
    var oldLines = splitLines(before);
    var newLines = splitLines(after);
    var script = editScript(oldLines, newLines);
    var hunks = groupHunks(script);
    var additions = 0;
    var deletions = 0;
    for (var line : script) {
      if (line.op() == Op.ADD) {
        additions++;
      } else if (line.op() == Op.DELETE) {
        deletions++;
      }
    }
    var changed = additions > 0 || deletions > 0;
    var unified = changed ? formatUnified(path, before == null, after == null, hunks) : "";
    return new Result(hunks, unified, additions, deletions, changed);
  }

  static List<String> splitLines(String text) {
    if (text == null || text.isEmpty()) {
      return List.of();
    }
    var lines = new ArrayList<String>();
    var start = 0;
    var len = text.length();
    for (var i = 0; i < len; i++) {
      if (text.charAt(i) == '\n') {
        var end = i > start && text.charAt(i - 1) == '\r' ? i - 1 : i;
        lines.add(text.substring(start, end));
        start = i + 1;
      }
    }
    if (start < len) {
      var end = text.charAt(len - 1) == '\r' ? len - 1 : len;
      lines.add(text.substring(start, end));
    }
    return lines;
  }

  private static List<DiffLine> editScript(List<String> oldLines, List<String> newLines) {
    var oldLen = oldLines.size();
    var newLen = newLines.size();
    var prefix = 0;
    while (prefix < oldLen
        && prefix < newLen
        && oldLines.get(prefix).equals(newLines.get(prefix))) {
      prefix++;
    }
    var suffix = 0;
    while (suffix < oldLen - prefix
        && suffix < newLen - prefix
        && oldLines.get(oldLen - 1 - suffix).equals(newLines.get(newLen - 1 - suffix))) {
      suffix++;
    }
    var a = oldLines.subList(prefix, oldLen - suffix);
    var b = newLines.subList(prefix, newLen - suffix);
    var middle = myers(a, b, prefix + 1, prefix + 1);
    var result = new ArrayList<DiffLine>(prefix + middle.size() + suffix);
    for (var i = 0; i < prefix; i++) {
      result.add(new DiffLine(Op.CONTEXT, oldLines.get(i), i + 1, i + 1));
    }
    result.addAll(middle);
    for (var i = 0; i < suffix; i++) {
      var oldIdx = oldLen - suffix + i;
      var newIdx = newLen - suffix + i;
      result.add(new DiffLine(Op.CONTEXT, oldLines.get(oldIdx), oldIdx + 1, newIdx + 1));
    }
    return result;
  }

  private static List<DiffLine> myers(List<String> a, List<String> b, int oldBase, int newBase) {
    var n = a.size();
    var m = b.size();
    if (n == 0 && m == 0) {
      return List.of();
    }
    if (n == 0) {
      return allOf(Op.ADD, b, newBase);
    }
    if (m == 0) {
      return allOf(Op.DELETE, a, oldBase);
    }
    var maxD = Math.min(n + m, MAX_EDIT_DISTANCE);
    var offset = maxD;
    var v = new int[2 * maxD + 1];
    var trace = new ArrayList<int[]>();
    for (var d = 0; d <= maxD; d++) {
      trace.add(v.clone());
      for (var k = -d; k <= d; k += 2) {
        var down = k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]);
        var x = down ? v[offset + k + 1] : v[offset + k - 1] + 1;
        var y = x - k;
        while (x < n && y < m && a.get(x).equals(b.get(y))) {
          x++;
          y++;
        }
        v[offset + k] = x;
        if (x >= n && y >= m) {
          return backtrack(a, b, trace, d, offset, oldBase, newBase);
        }
      }
    }
    var fallback = new ArrayList<DiffLine>(n + m);
    fallback.addAll(allOf(Op.DELETE, a, oldBase));
    fallback.addAll(allOf(Op.ADD, b, newBase));
    return fallback;
  }

  private static List<DiffLine> allOf(Op op, List<String> lines, int base) {
    var out = new ArrayList<DiffLine>(lines.size());
    for (var i = 0; i < lines.size(); i++) {
      out.add(
          op == Op.ADD
              ? new DiffLine(Op.ADD, lines.get(i), null, base + i)
              : new DiffLine(Op.DELETE, lines.get(i), base + i, null));
    }
    return out;
  }

  private static List<DiffLine> backtrack(
      List<String> a,
      List<String> b,
      List<int[]> trace,
      int depth,
      int offset,
      int oldBase,
      int newBase) {
    var reversed = new ArrayList<DiffLine>();
    var x = a.size();
    var y = b.size();
    for (var d = depth; d > 0; d--) {
      var prev = trace.get(d);
      var k = x - y;
      var down = k == -d || (k != d && prev[offset + k - 1] < prev[offset + k + 1]);
      var prevK = down ? k + 1 : k - 1;
      var prevX = prev[offset + prevK];
      var prevY = prevX - prevK;
      while (x > prevX && y > prevY) {
        x--;
        y--;
        reversed.add(new DiffLine(Op.CONTEXT, a.get(x), oldBase + x, newBase + y));
      }
      if (x == prevX) {
        y--;
        reversed.add(new DiffLine(Op.ADD, b.get(y), null, newBase + y));
      } else {
        x--;
        reversed.add(new DiffLine(Op.DELETE, a.get(x), oldBase + x, null));
      }
    }
    while (x > 0 && y > 0) {
      x--;
      y--;
      reversed.add(new DiffLine(Op.CONTEXT, a.get(x), oldBase + x, newBase + y));
    }
    Collections.reverse(reversed);
    return reversed;
  }

  private static List<Hunk> groupHunks(List<DiffLine> script) {
    var changeIndexes = new ArrayList<Integer>();
    for (var i = 0; i < script.size(); i++) {
      if (script.get(i).op() != Op.CONTEXT) {
        changeIndexes.add(i);
      }
    }
    if (changeIndexes.isEmpty()) {
      return List.of();
    }
    var hunks = new ArrayList<Hunk>();
    var rangeStart = Math.max(0, changeIndexes.getFirst() - CONTEXT_LINES);
    var rangeEnd = Math.min(script.size(), changeIndexes.getFirst() + CONTEXT_LINES + 1);
    for (var i = 1; i < changeIndexes.size(); i++) {
      var idx = changeIndexes.get(i);
      var nextStart = Math.max(0, idx - CONTEXT_LINES);
      if (nextStart <= rangeEnd) {
        rangeEnd = Math.min(script.size(), idx + CONTEXT_LINES + 1);
      } else {
        hunks.add(buildHunk(script.subList(rangeStart, rangeEnd)));
        rangeStart = nextStart;
        rangeEnd = Math.min(script.size(), idx + CONTEXT_LINES + 1);
      }
    }
    hunks.add(buildHunk(script.subList(rangeStart, rangeEnd)));
    return hunks;
  }

  private static Hunk buildHunk(List<DiffLine> lines) {
    var oldStart = 0;
    var oldCount = 0;
    var newStart = 0;
    var newCount = 0;
    for (var line : lines) {
      if (line.oldLine() != null) {
        if (oldStart == 0) {
          oldStart = line.oldLine();
        }
        oldCount++;
      }
      if (line.newLine() != null) {
        if (newStart == 0) {
          newStart = line.newLine();
        }
        newCount++;
      }
    }
    return new Hunk(oldStart, oldCount, newStart, newCount, lines);
  }

  private static String formatUnified(
      String path, boolean added, boolean deleted, List<Hunk> hunks) {
    var sb = new StringBuilder();
    sb.append(added ? "--- /dev/null\n" : "--- a/" + path + "\n");
    sb.append(deleted ? "+++ /dev/null\n" : "+++ b/" + path + "\n");
    for (var hunk : hunks) {
      sb.append("@@ -")
          .append(hunk.oldStart())
          .append(',')
          .append(hunk.oldCount())
          .append(" +")
          .append(hunk.newStart())
          .append(',')
          .append(hunk.newCount())
          .append(" @@\n");
      for (var line : hunk.lines()) {
        sb.append(line.op().prefix()).append(line.text()).append('\n');
      }
    }
    return sb.toString();
  }
}
