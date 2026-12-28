/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Test;

class LineDiffTest {

  @Test
  void unchangedTextProducesEmptyHunksAndNoUnifiedOutput() {
    var result = LineDiff.diff("docs/spec.md", "alpha\nbeta\ngamma\n", "alpha\nbeta\ngamma\n");

    assertFalse(result.changed());
    assertEquals(0, result.additions());
    assertEquals(0, result.deletions());
    assertEquals(List.of(), result.hunks());
    assertEquals("", result.unified());
  }

  @Test
  void modifiedFileProducesStructuredHunkAndUnifiedDiff() {
    var result =
        LineDiff.diff(
            "docs/spec.md", "line1\nline2\nline3\nline4\n", "line1\nline2-edited\nline3\nline4\n");

    assertTrue(result.changed());
    assertEquals(1, result.additions());
    assertEquals(1, result.deletions());
    assertEquals(1, result.hunks().size());
    var hunk = result.hunks().getFirst();
    assertEquals(1, hunk.oldStart());
    assertEquals(4, hunk.oldCount());
    assertEquals(1, hunk.newStart());
    assertEquals(4, hunk.newCount());
    assertEquals(
        """
        --- a/docs/spec.md
        +++ b/docs/spec.md
        @@ -1,4 +1,4 @@
         line1
        -line2
        +line2-edited
         line3
         line4
        """,
        result.unified());
  }

  @Test
  void addedFileProducesAllAdditionsFromNullBaseline() {
    var result = LineDiff.diff("new.md", null, "first\nsecond\n");

    assertTrue(result.changed());
    assertEquals(2, result.additions());
    assertEquals(0, result.deletions());
    assertEquals(1, result.hunks().size());
    var hunk = result.hunks().getFirst();
    assertEquals(0, hunk.oldStart());
    assertEquals(0, hunk.oldCount());
    assertEquals(1, hunk.newStart());
    assertEquals(2, hunk.newCount());
    assertTrue(result.unified().startsWith("--- /dev/null\n+++ b/new.md\n@@ -0,0 +1,2 @@\n"));
  }

  @Test
  void deletedFileProducesAllDeletionsToNullTarget() {
    var result = LineDiff.diff("gone.md", "one\ntwo\n", null);

    assertTrue(result.changed());
    assertEquals(0, result.additions());
    assertEquals(2, result.deletions());
    assertEquals(1, result.hunks().size());
    var hunk = result.hunks().getFirst();
    assertEquals(1, hunk.oldStart());
    assertEquals(2, hunk.oldCount());
    assertEquals(0, hunk.newStart());
    assertEquals(0, hunk.newCount());
    assertTrue(result.unified().startsWith("--- a/gone.md\n+++ /dev/null\n@@ -1,2 +0,0 @@\n"));
  }

  @Test
  void distantEditsSplitIntoSeparateHunksAndNormalizeCrlf() {
    var before =
        IntStream.rangeClosed(1, 20).mapToObj(i -> "row-" + i).collect(Collectors.joining("\r\n"));
    var after =
        IntStream.rangeClosed(1, 20)
            .mapToObj(i -> i == 2 ? "row-2-new" : i == 19 ? "row-19-new" : "row-" + i)
            .collect(Collectors.joining("\n"));

    var result = LineDiff.diff("long.txt", before, after);

    assertEquals(2, result.hunks().size());
    assertEquals(2, result.additions());
    assertEquals(2, result.deletions());
  }

  @Test
  void largeUnrelatedDiffUsesBoundedFallbackWithoutFailing() {
    var before =
        IntStream.rangeClosed(1, 700).mapToObj(i -> "old-" + i).collect(Collectors.joining("\n"));
    var after =
        IntStream.rangeClosed(1, 700).mapToObj(i -> "new-" + i).collect(Collectors.joining("\n"));

    var result = LineDiff.diff("big.txt", before, after);

    assertTrue(result.changed());
    assertEquals(700, result.deletions());
    assertEquals(700, result.additions());
  }

  @Test
  void binaryDetectionFindsNulBytes() {
    assertFalse(LineDiff.isBinary("hello world\n".getBytes(StandardCharsets.UTF_8)));
    assertTrue(LineDiff.isBinary(new byte[] {0x25, 0x50, 0x44, 0x46, 0x00, 0x01}));
  }

  @Test
  void portalPortsEnforcesAllowedBlockedAndAutoDetectedRanges() {
    assertTrue(PortalPorts.isAllowed(80));
    assertTrue(PortalPorts.isAllowed(443));
    assertTrue(PortalPorts.isAllowed(1024));
    assertTrue(PortalPorts.isAllowed(3000));
    assertTrue(PortalPorts.isAllowed(65535));
    assertFalse(PortalPorts.isAllowed(22));
    assertFalse(PortalPorts.isAllowed(25));
    assertFalse(PortalPorts.isAllowed(53));
    assertFalse(PortalPorts.isAllowed(111));
    assertFalse(PortalPorts.isAllowed(2375));
    assertFalse(PortalPorts.isAllowed(2376));
    assertFalse(PortalPorts.isAllowed(1023));
    assertFalse(PortalPorts.isAllowed(65536));
    assertTrue(PortalPorts.isAutoDetected(3000));
    assertFalse(PortalPorts.isAutoDetected(60000));
    assertEquals(8080, PortalPorts.parseAndValidate("8080"));
    assertThrows(IllegalArgumentException.class, () -> PortalPorts.parseAndValidate(""));
    assertThrows(IllegalArgumentException.class, () -> PortalPorts.parseAndValidate("abc"));
    assertThrows(IllegalArgumentException.class, () -> PortalPorts.parseAndValidate("22"));
  }

  @Test
  void lineMergeCombinesStrictlyDisjointAndIdenticalEditsAndRefusesOverlapsOrAdjacency() {
    var base = "line1\nline2\nline3\nline4\nline5\n";
    var current = "line1-cur\nline2\nline3\nline4\nline5\n";
    var incoming = "line1\nline2\nline3\nline4\nline5-inc\n";
    assertEquals(
        "line1-cur\nline2\nline3\nline4\nline5-inc\n",
        LineMerge.merge(base, current, incoming).orElseThrow());
    assertEquals(
        "line1-cur\nline2\nline3\nline4\nline5-inc\n",
        LineMerge.merge(base, incoming, current).orElseThrow());

    assertEquals(current, LineMerge.merge(base, current, current).orElseThrow());
    assertEquals(incoming, LineMerge.merge(base, base, incoming).orElseThrow());
    assertEquals(current, LineMerge.merge(base, current, base).orElseThrow());

    var bothSameTopPlusDisjoint = "line1-same\nline2\nline3\nline4\nline5-inc\n";
    var curSameTop = "line1-same\nline2\nline3-cur\nline4\nline5\n";
    assertEquals(
        "line1-same\nline2\nline3-cur\nline4\nline5-inc\n",
        LineMerge.merge(base, curSameTop, bothSameTopPlusDisjoint).orElseThrow());

    var adjacent = "line1\nline2-inc\nline3\nline4\nline5\n";
    assertTrue(LineMerge.merge(base, current, adjacent).isEmpty());

    var overlapping = "line1-inc\nline2\nline3\nline4\nline5\n";
    assertTrue(LineMerge.merge(base, current, overlapping).isEmpty());

    var insertTop = "header\n" + base;
    var insertBottom = base + "footer\n";
    assertEquals(
        "header\n" + base + "footer\n",
        LineMerge.merge(base, insertTop, insertBottom).orElseThrow());
    assertTrue(LineMerge.merge(base, base + "a\n", base + "b\n").isEmpty());
    assertTrue(LineMerge.merge("", "a\n", "b\n").isEmpty());

    var crlfBase = "a\r\nb\r\nc";
    var crlfCur = "a1\r\nb\r\nc";
    var crlfInc = "a\r\nb\r\nc1";
    assertEquals("a1\r\nb\r\nc1", LineMerge.merge(crlfBase, crlfCur, crlfInc).orElseThrow());

    var deleteLine1 = "line2\nline3\nline4\nline5\n";
    var editLine3 = "line1\nline2\nline3-inc\nline4\nline5\n";
    assertEquals(
        "line2\nline3-inc\nline4\nline5\n",
        LineMerge.merge(base, deleteLine1, editLine3).orElseThrow());
    assertTrue(LineMerge.merge(base, deleteLine1, adjacent).isEmpty());
  }
}
