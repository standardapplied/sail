/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.traces;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.Sqlite;
import java.io.StringWriter;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class ColdTraceStoreTest {

  private static final Instant FIXED = Instant.parse("2026-12-17T04:00:00Z");

  @TempDir Path dir;

  @Test
  void computeRlEligibleIsFailClosed() {
    assertFalse(ColdTraceStore.computeRlEligible(false, false));
    assertFalse(ColdTraceStore.computeRlEligible(false, true));
    assertFalse(ColdTraceStore.computeRlEligible(true, true));
    assertTrue(ColdTraceStore.computeRlEligible(true, false));
  }

  @ParameterizedTest
  @ValueSource(
      strings = {
        "",
        " ",
        ".hidden",
        "..",
        "../escape",
        "a/b",
        "a\\b",
        "trace..evil",
        "-leading-dash",
        "has space",
        "semi;colon"
      })
  void unsafeTraceIdsAreRejected(String badId) {
    assertThrows(IllegalArgumentException.class, () -> ColdTraceStore.requireSafeTraceId(badId));
  }

  @Test
  void nullAndOversizeTraceIdsAreRejected() {
    assertThrows(IllegalArgumentException.class, () -> ColdTraceStore.requireSafeTraceId(null));
    assertThrows(
        IllegalArgumentException.class, () -> ColdTraceStore.requireSafeTraceId("a".repeat(129)));
    assertEquals("a".repeat(128), ColdTraceStore.requireSafeTraceId("a".repeat(128)));
  }

  @Test
  void concatenatedGzipJsonlSurvivesRestartAndMultipleAppends() throws Exception {
    var gzFile = dir.resolve("2026-12").resolve("run_multi.jsonl.gz");
    assertEquals(List.of(), GzipJsonlFiles.readLines(gzFile));

    GzipJsonlFiles.appendLine(gzFile, "{\"seq\":1,\"kind\":\"start\"}");
    GzipJsonlFiles.appendLines(gzFile, List.of("{\"seq\":2,\"kind\":\"tool\"}", "{\"seq\":3}"));
    GzipJsonlFiles.appendLines(gzFile, List.of());
    GzipJsonlFiles.appendLine(gzFile, "{\"seq\":4,\"kind\":\"end\"}");

    var header = Files.readAllBytes(gzFile);
    assertEquals((byte) 0x1f, header[0]);
    assertEquals((byte) 0x8b, header[1]);
    assertEquals(
        List.of(
            "{\"seq\":1,\"kind\":\"start\"}",
            "{\"seq\":2,\"kind\":\"tool\"}",
            "{\"seq\":3}",
            "{\"seq\":4,\"kind\":\"end\"}"),
        GzipJsonlFiles.readLines(gzFile));

    assertThrows(IllegalArgumentException.class, () -> GzipJsonlFiles.appendLine(gzFile, "a\nb"));
    assertThrows(IllegalArgumentException.class, () -> GzipJsonlFiles.appendLine(gzFile, "a\rb"));
    assertThrows(IllegalArgumentException.class, () -> GzipJsonlFiles.appendLine(gzFile, null));
  }

  @Test
  void lifecyclePersistsAcrossRestartInSeparateWalDatabase() throws Exception {
    var tracesDir = dir.resolve("traces");
    try (var store = new ColdTraceStore(tracesDir, () -> FIXED)) {
      var opened =
          store.openRun(
              new ColdTraceStore.OpenRun(
                  "trace-01",
                  "run-01",
                  "co-acme",
                  "th-1",
                  "ag-dev",
                  "harness",
                  "claude-sonnet-5",
                  true,
                  true,
                  false));
      assertEquals("2026-12/run_trace-01.jsonl.gz", opened.filePath());
      assertEquals("running", opened.status());
      assertTrue(opened.rlEligible());
      assertTrue(opened.cloaked());
      assertEquals(FIXED, opened.createdAt());

      store.appendEvent("trace-01", "{\"type\":\"turn.start\",\"prompt\":\"fix bug\"}");
      store.recordReward("trace-01", new ColdTraceStore.RewardUpdate(true, null, null, null));
    }

    assertTrue(Files.exists(tracesDir.resolve("traces.db")));
    assertFalse(Files.exists(tracesDir.resolve("sail.db")));
    try (var raw = Sqlite.open(tracesDir.resolve("traces.db"))) {
      var mode = raw.queryOne("PRAGMA journal_mode", row -> row.text(0)).orElseThrow();
      assertEquals("wal", mode);
    }

    try (var reopened = new ColdTraceStore(tracesDir, () -> FIXED.plusSeconds(30))) {
      reopened.appendEvent("trace-01", "{\"type\":\"turn.done\",\"ok\":true}");
      reopened.recordReward(
          "trace-01", new ColdTraceStore.RewardUpdate(null, true, false, "merged"));
      reopened.finishRun("trace-01", "completed", 1200L, 350L, 4200L);

      var found = reopened.find("trace-01").orElseThrow();
      assertEquals("completed", found.status());
      assertEquals(1200L, found.tokensIn());
      assertEquals(350L, found.tokensOut());
      assertEquals(4200L, found.costMicroUsd());
      assertEquals(Boolean.TRUE, found.humanApproved());
      assertTrue(found.humanSteered());
      assertFalse(found.zfsReverted());
      assertEquals("merged", found.taskOutcome());
      assertEquals(
          List.of(
              "{\"type\":\"turn.start\",\"prompt\":\"fix bug\"}",
              "{\"type\":\"turn.done\",\"ok\":true}"),
          reopened.readEvents("trace-01"));
    }
  }

  @Test
  void exportRlEligibleStrictlyExcludesNonEligibleAndRestrictedTraces() throws Exception {
    var tracesDir = dir.resolve("traces");
    try (var store = new ColdTraceStore(tracesDir, () -> FIXED)) {
      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-ok-a", "r1", "co-a", "th-1", "ag-1", "harness", "gpt-5", false, true, false));
      store.appendEvent("tr-ok-a", "{\"step\":1,\"text\":\"hello\"}");
      store.recordReward(
          "tr-ok-a", new ColdTraceStore.RewardUpdate(true, false, false, "verified"));
      store.finishRun("tr-ok-a", "completed", 100L, 50L, 250L);

      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-restricted",
              "r2",
              "co-a",
              "th-secret",
              "ag-1",
              "harness",
              "gpt-5",
              false,
              true,
              true));
      store.appendEvent("tr-restricted", "{\"secret\":\"must-never-export\"}");
      store.finishRun("tr-restricted", "completed", 50L, 10L, 100L);

      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-optout", "r3", "co-a", "th-2", "ag-1", "harness", "gpt-5", false, false, false));
      store.appendEvent("tr-optout", "{\"optout\":\"must-never-export\"}");
      store.finishRun("tr-optout", "completed", 50L, 10L, 100L);

      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-ok-b", "r4", "co-b", "th-3", "ag-2", "helios", "claude-4", true, true, false));
      store.appendEvent("tr-ok-b", "{\"step\":1,\"text\":\"beta\"}");
      store.finishRun("tr-ok-b", "completed", 200L, 80L, 500L);

      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-running", "r5", "co-a", "th-4", "ag-1", "harness", "gpt-5", false, true, false));
      store.appendEvent("tr-running", "{\"step\":1,\"text\":\"still-in-flight\"}");

      var allOut = new StringWriter();
      assertEquals(2, store.exportRlEligible(null, allOut));
      var allText = allOut.toString();
      assertFalse(allText.contains("must-never-export"));
      assertFalse(allText.contains("tr-restricted"));
      assertFalse(allText.contains("tr-optout"));
      assertFalse(allText.contains("tr-running"));
      assertFalse(allText.contains("still-in-flight"));

      var lines = allText.lines().toList();
      assertEquals(2, lines.size());
      var first = YamlUtil.parseMap(lines.getFirst());
      assertEquals("tr-ok-a", first.get("trace_id"));
      assertEquals("co-a", first.get("company_id"));
      assertEquals(Boolean.TRUE, first.get("rl_eligible"));
      assertEquals(Boolean.TRUE, first.get("human_approved"));
      assertEquals("verified", first.get("task_outcome"));
      @SuppressWarnings("unchecked")
      var events = (List<Map<String, Object>>) first.get("events");
      assertEquals(1, events.size());
      assertEquals("hello", events.getFirst().get("text"));

      var scopedOut = new StringWriter();
      assertEquals(1, store.exportRlEligible("co-b", scopedOut));
      var scopedLines = scopedOut.toString().lines().toList();
      assertEquals(1, scopedLines.size());
      assertEquals("tr-ok-b", YamlUtil.parseMap(scopedLines.getFirst()).get("trace_id"));
    }
  }

  @Test
  void unknownTraceAndNegativeUsageAreRejected() {
    try (var store = new ColdTraceStore(dir.resolve("traces"), () -> FIXED)) {
      assertNull(store.find("missing-1").orElse(null));
      assertThrows(
          IllegalArgumentException.class, () -> store.appendEvent("missing-1", "{\"a\":1}"));
      assertThrows(IllegalArgumentException.class, () -> store.readEvents("missing-1"));
      assertThrows(
          IllegalArgumentException.class,
          () ->
              store.recordReward(
                  "missing-1", new ColdTraceStore.RewardUpdate(true, null, null, null)));
      assertThrows(
          IllegalArgumentException.class,
          () -> store.finishRun("missing-1", "completed", 1L, 1L, 1L));

      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-neg", "r1", "co-a", "th-1", "ag-1", "harness", "m1", false, false, false));
      assertThrows(
          IllegalArgumentException.class,
          () -> store.finishRun("tr-neg", "completed", -1L, 0L, 0L));
      assertThrows(
          IllegalArgumentException.class,
          () -> store.finishRun("tr-neg", "completed", 0L, -1L, 0L));
      assertThrows(
          IllegalArgumentException.class,
          () -> store.finishRun("tr-neg", "completed", 0L, 0L, -1L));
    }
  }

  @Test
  @EnabledOnOs(OS.LINUX)
  void enforcesPrivatePermissionsRejectsSymlinksAndBadDbFilePaths() throws Exception {
    var outside = Files.createDirectories(dir.resolve("outside"));
    var linkRoot = dir.resolve("linked-traces");
    Files.createSymbolicLink(linkRoot, outside);
    assertThrows(UncheckedIOException.class, () -> new ColdTraceStore(linkRoot, () -> FIXED));

    var tracesDir = dir.resolve("private-traces");
    try (var store = new ColdTraceStore(tracesDir, () -> FIXED)) {
      assertEquals(
          "rwx------", PosixFilePermissions.toString(Files.getPosixFilePermissions(tracesDir)));
      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-sym", "r1", "co-a", "th-1", "ag-1", "harness", "m1", false, true, false));
      var monthDir = tracesDir.resolve("2026-12");
      assertEquals(
          "rwx------", PosixFilePermissions.toString(Files.getPosixFilePermissions(monthDir)));

      var targetFile = monthDir.resolve("run_tr-sym.jsonl.gz");
      var outsideFile = outside.resolve("escaped.jsonl.gz");
      Files.writeString(outsideFile, "nope");
      Files.createSymbolicLink(targetFile, outsideFile);
      assertThrows(IllegalArgumentException.class, () -> store.readEvents("tr-sym"));
      assertThrows(IllegalArgumentException.class, () -> store.appendEvent("tr-sym", "{\"a\":1}"));
      Files.delete(targetFile);

      try (var raw = Sqlite.open(tracesDir.resolve("traces.db"))) {
        raw.execute(
            "UPDATE traces SET file_path = '../outside/escaped.jsonl.gz' WHERE trace_id = 'tr-sym'");
      }
      assertThrows(IllegalArgumentException.class, () -> store.readEvents("tr-sym"));
    }
  }

  @Test
  void traceExporterDoesNotCreateMissingStoreAndPreservesExistingOutputOnFailure()
      throws Exception {
    var missingDir = dir.resolve("never-created");
    var out = new StringWriter();
    assertEquals(0, TraceExporter.exportRlJsonl(missingDir, null, out));
    assertFalse(Files.exists(missingDir));
    assertEquals("", out.toString());

    var tracesDir = dir.resolve("export-traces");
    try (var store = new ColdTraceStore(tracesDir, () -> FIXED)) {
      store.openRun(
          new ColdTraceStore.OpenRun(
              "tr-bad", "r1", "co-a", "th-1", "ag-1", "harness", "m1", false, true, false));
      store.finishRun("tr-bad", "completed", 1L, 1L, 1L);
    }
    try (var raw = Sqlite.open(tracesDir.resolve("traces.db"))) {
      raw.execute("UPDATE traces SET file_path = 'bad/path.gz' WHERE trace_id = 'tr-bad'");
    }
    var existingOut = dir.resolve("existing.jsonl");
    Files.writeString(existingOut, "keep-me\n");
    assertThrows(
        IllegalArgumentException.class,
        () -> TraceExporter.exportRlJsonl(tracesDir, null, existingOut));
    assertEquals("keep-me\n", Files.readString(existingOut));
  }

  @Test
  void unfilteredListRecentUsesCreatedIndexWithoutTempSortAndUpgradesLegacyDb() throws Exception {
    var tracesDir = dir.resolve("indexed-traces");
    try (var store = new ColdTraceStore(tracesDir, () -> FIXED)) {
      for (var i = 0; i < 5; i++) {
        store.openRun(
            new ColdTraceStore.OpenRun(
                "tr-idx-" + i,
                "run-" + i,
                "co-a",
                "th-" + i,
                "claude-code",
                "harness",
                "m1",
                false,
                false,
                false));
      }
      var listed = store.listRecent(null, 3);
      assertEquals(3, listed.size());
    }
    try (var raw = Sqlite.open(tracesDir.resolve("traces.db"))) {
      var plan =
          raw.query(
              "EXPLAIN QUERY PLAN SELECT trace_id FROM traces"
                  + " ORDER BY created_at DESC, trace_id DESC LIMIT ?1",
              row -> row.text(3),
              50);
      assertTrue(
          plan.stream().anyMatch(p -> p.contains("idx_traces_created")),
          "unfiltered listRecent must use idx_traces_created: " + plan);
      assertTrue(
          plan.stream().noneMatch(p -> p.contains("TEMP B-TREE")),
          "unfiltered listRecent must not temp-sort: " + plan);

      // Dropping idx_traces_created simulates a pre-K4 traces.db; reopening restores it.
      raw.execute("DROP INDEX idx_traces_created");
    }
    try (var reopened = new ColdTraceStore(tracesDir, () -> FIXED)) {
      assertEquals(5, reopened.listRecent(null, 50).size());
    }
    try (var raw = Sqlite.open(tracesDir.resolve("traces.db"))) {
      var indexes =
          raw.query(
              "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'idx_traces_created'",
              row -> row.text(0));
      assertEquals(List.of("idx_traces_created"), indexes);
    }
  }
}
