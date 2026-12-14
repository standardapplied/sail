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
}
