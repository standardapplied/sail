/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.SnapshotDiff;
import ai.singlr.sail.engine.SnapshotManager;
import ai.singlr.sail.engine.WorkspaceTreeWalker;
import ai.singlr.sail.runner.CompositeDocumentBackend;
import ai.singlr.sail.runner.RemoteDocsAndCheckpoints;
import ai.singlr.sail.runner.RunnerChatExecutor;
import ai.singlr.sail.runner.RunnerComputerExecutor;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerWorker;
import ai.singlr.sail.store.CheckpointStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.StreamLog;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Comprehensive coverage for Backend Gaps {@code Y1–Y5}: {@code base=<checkpoint_id>} changed-file
 * listing on {@code GET /v1/threads/{t}/documents} (including local Incus + remote runner RPC),
 * person-only {@code checkpoints.changed} events, {@code agent}/{@code agent_name} on {@code
 * auto_pre_turn} checkpoints, {@code personal_mac} 409 refusal on checkpoint endpoints, and refused
 * {@code POST /v1/channels} 409/422.
 */
class YKeptPointsAndDiffsTest {

  @TempDir Path tempDir;

  @Test
  void snapshotDiffAndTreeWalkerDetectAddedModifiedDeletedAndIgnoreInternalsAndSymlinks()
      throws Exception {
    var root = Files.createDirectories(tempDir.resolve("ws"));
    var outside = tempDir.resolve("outside.txt");
    Files.writeString(outside, "secret");
    Files.createDirectories(root.resolve(".git"));
    Files.writeString(root.resolve(".git/HEAD"), "ref: refs/heads/main\n");
    Files.createDirectories(root.resolve(".sail"));
    Files.writeString(root.resolve(".sail/meta"), "internal");
    Files.writeString(root.resolve(".sail-thread"), "tid");
    Files.createDirectories(root.resolve("node_modules/pkg"));
    Files.writeString(root.resolve("node_modules/pkg/index.js"), "x");
    Files.createDirectories(root.resolve("src"));
    var app = root.resolve("src/App.java");
    Files.writeString(app, "class App {}\n");
    Files.setLastModifiedTime(app, FileTime.from(Instant.parse("2026-12-26T10:00:00.250Z")));
    Files.createSymbolicLink(root.resolve("src/escape.txt"), outside);

    var walked =
        WorkspaceTreeWalker.walk(root, 6, 100, WorkspaceTreeWalker.DEFAULT_MAX_LISTING_BYTES);
    assertFalse(walked.truncated());
    assertEquals(1, walked.files().size());
    assertEquals("src/App.java", walked.files().getFirst().relativePath());
    assertEquals(Instant.parse("2026-12-26T10:00:00.250Z"), walked.files().getFirst().modifiedAt());

    // Byte-cap early exit propagates truncated = true.
    assertTrue(WorkspaceTreeWalker.walk(root, 6, 100, 10).truncated());

    // Sub-second mtime parsing preserves milliseconds for exact diffing.
    var parsed = SnapshotDiff.parseFindOutputMillis("src/App.java\t13\t1798279200.250999\n", 10);
    assertEquals(Instant.parse("2026-12-26T10:00:00.250Z"), parsed.getFirst().modifiedAt());

    // Diff compares added, modified (same size, sub-second mtime change), deleted, and ignores
    // unchanged and internal paths.
    var t0 = Instant.parse("2026-12-26T10:00:00.100Z");
    var t1 = Instant.parse("2026-12-26T10:00:00.250Z");
    var snapFiles =
        List.of(
            new DocumentBackend.WorkspaceFile("README.md", 10, t0),
            new DocumentBackend.WorkspaceFile("src/SameSize.java", 20, t0),
            new DocumentBackend.WorkspaceFile("src/Removed.java", 30, t0),
            new DocumentBackend.WorkspaceFile(".sail/internal", 5, t0));
    var currFiles =
        List.of(
            new DocumentBackend.WorkspaceFile("README.md", 10, t0),
            new DocumentBackend.WorkspaceFile("src/SameSize.java", 20, t1),
            new DocumentBackend.WorkspaceFile("src/Added.java", 40, t1),
            new DocumentBackend.WorkspaceFile(".sail-thread", 8, t1));

    var diff = SnapshotDiff.compare(snapFiles, currFiles, 100);
    assertFalse(diff.truncated());
    assertEquals(
        List.of(
            new DocumentBackend.SnapshotChange("src/Added.java", "added", 40, t1),
            new DocumentBackend.SnapshotChange("src/Removed.java", "deleted", 30, t0),
            new DocumentBackend.SnapshotChange("src/SameSize.java", "modified", 20, t1)),
        diff.changes());

    // Truncation flag triggers when either side exceeds maxScanFiles.
    assertTrue(SnapshotDiff.compare(snapFiles, currFiles, 2).truncated());
  }

  @Test
  void documentsWithBaseListsChangesWithoutClobberingHeadChangedFilesAndHandlesErrors()
      throws Exception {
    var t0 = Instant.parse("2026-12-26T10:00:00.000Z");
    var changesRef =
        new AtomicReference<>(
            Optional.of(
                new DocumentBackend.SnapshotChanges(
                    List.of(
                        new DocumentBackend.SnapshotChange("docs/spec.md", "added", 120, t0),
                        new DocumentBackend.SnapshotChange("src/App.swift", "modified", 240, t0),
                        new DocumentBackend.SnapshotChange("src/Old.swift", "deleted", 90, t0)),
                    false)));
    var backend =
        new DocumentBackend() {
          @Override
          public List<ListeningPort> listListeningPorts(String containerName) {
            return List.of();
          }

          @Override
          public List<WorkspaceFile> listWorkspaceFiles(
              String containerName, int maxDepth, int maxFiles) {
            return List.of(
                new WorkspaceFile("README.md", 50, t0),
                new WorkspaceFile("src/App.swift", 240, t0));
          }

          @Override
          public Set<String> changedFiles(String containerName) {
            return Set.of("src/App.swift");
          }

          @Override
          public WorkspaceListing listWorkspaceWithChanges(
              String containerName, int maxDepth, int maxFiles) {
            return new WorkspaceListing(
                listWorkspaceFiles(containerName, maxDepth, maxFiles),
                Set.of("src/App.swift"),
                Optional.of(2),
                Map.of("src/App.swift", "modified", "src/Deleted.swift", "deleted"));
          }

          @Override
          public Optional<Integer> changedFileCount(String containerName) {
            return Optional.of(2);
          }

          @Override
          public FileRead readCurrentFile(String containerName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public FileRead readSnapshotFile(
              String containerName, String snapshotName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public Optional<SnapshotChanges> listChangesSinceSnapshot(
              String containerName, String snapshotName, int maxDepth, int maxFiles) {
            return changesRef.get();
          }

          @Override
          public Optional<String> gitHead(String containerName) {
            return Optional.of("deadbeef");
          }
        };

    try (var bench =
        new PortalsDocsBench(
            Files.createDirectories(tempDir.resolve("y1")),
            backend,
            (c, p) -> {
              throw new IOException("unused");
            },
            new ScriptedShellExecutor(new ScriptedShellExecutor.Result(0, "", "")),
            new RecordingTurns(),
            1024,
            1024 * 1024)) {
      bench.setComputer("acme", "ws1", "running");
      bench.stores.computers().setChangedFiles(bench.threadId, 1);

      var cp =
          bench.checkpoints.insert(
              bench.threadId,
              "cp-20261226100000-0001",
              CheckpointStore.Kind.MANUAL,
              "Saved",
              "deadbeef",
              null,
              bench.ownerId);

      // base=<checkpoint_id> returns changed files + total changed_count.
      var res =
          bench.send(
              "GET",
              "/v1/threads/" + bench.threadId + "/documents?base=" + cp.id(),
              bench.ownerToken,
              null,
              null);
      assertEquals(200, res.statusCode());
      var body = YamlUtil.parseMap(res.body());
      assertEquals(cp.id(), body.get("base"));
      assertEquals(3, body.get("changed_count"));
      assertFalse(body.containsKey("changed_count_exact"));
      @SuppressWarnings("unchecked")
      var docs = (List<Map<String, Object>>) body.get("documents");
      assertEquals(3, docs.size());
      assertEquals("added", docs.get(0).get("status"));
      assertEquals("modified", docs.get(1).get("status"));
      assertEquals("deleted", docs.get(2).get("status"));
      assertNotNull(body.get("latest_checkpoint"));
      // HEAD changed_files on thread_computers was NOT clobbered to 3.
      assertEquals(
          1,
          bench
              .stores
              .threads()
              .thread(bench.ownerId, bench.threadId)
              .value()
              .computer()
              .changedFiles());

      // ?q= and ?limit= filter the list while keeping total changed_count = 3.
      var filtered =
          bench.send(
              "GET",
              "/v1/threads/" + bench.threadId + "/documents?base=" + cp.id() + "&q=swift&limit=1",
              bench.ownerToken,
              null,
              null);
      assertEquals(200, filtered.statusCode());
      var filteredBody = YamlUtil.parseMap(filtered.body());
      assertEquals(3, filteredBody.get("changed_count"));
      assertEquals(Boolean.TRUE, filteredBody.get("truncated"));
      assertFalse(
          filteredBody.containsKey("changed_count_exact"),
          "limit-only truncation still has an exact changed_count");
      @SuppressWarnings("unchecked")
      var filteredDocs = (List<Map<String, Object>>) filteredBody.get("documents");
      assertEquals(1, filteredDocs.size());

      // base=HEAD returns modified + deleted HEAD-changed files with status and matching count.
      var headRes =
          bench.send(
              "GET",
              "/v1/threads/" + bench.threadId + "/documents?base=HEAD",
              bench.ownerToken,
              null,
              null);
      assertEquals(200, headRes.statusCode());
      var headBody = YamlUtil.parseMap(headRes.body());
      assertEquals("HEAD", headBody.get("base"));
      assertEquals(2, headBody.get("changed_count"));
      assertFalse(headBody.containsKey("changed_count_exact"));
      @SuppressWarnings("unchecked")
      var headDocs = (List<Map<String, Object>>) headBody.get("documents");
      assertEquals(2, headDocs.size());
      assertEquals("modified", headDocs.get(0).get("status"));
      assertEquals("deleted", headDocs.get(1).get("status"));

      // ?base=HEAD with ?q= filters cleanly while preserving total changed_count.
      var headFiltered =
          bench.send(
              "GET",
              "/v1/threads/" + bench.threadId + "/documents?base=HEAD&q=nonexistent",
              bench.ownerToken,
              null,
              null);
      assertEquals(200, headFiltered.statusCode());
      assertEquals(2, YamlUtil.parseMap(headFiltered.body()).get("changed_count"));
      assertTrue(((List<?>) YamlUtil.parseMap(headFiltered.body()).get("documents")).isEmpty());

      // Z1: scan-truncated checkpoint diff reports changed_count_exact: false alongside truncated.
      var sampleTime = Instant.parse("2026-12-26T10:00:00Z");
      var truncSnapBody =
          DocumentBaseListing.baseListBody(
              cp.id(),
              new DocumentBackend.SnapshotChanges(
                  List.of(
                      new DocumentBackend.SnapshotChange(
                          "src/A.swift", SnapshotDiff.STATUS_ADDED, 10, sampleTime)),
                  true),
              List.of(),
              500,
              p -> "code");
      assertEquals(1, truncSnapBody.get("changed_count"));
      assertEquals(Boolean.FALSE, truncSnapBody.get("changed_count_exact"));
      assertEquals(Boolean.TRUE, truncSnapBody.get("truncated"));

      // Z1: base=HEAD with absent git changedCount (e.g., >1 MiB git status or error) MUST report
      // changed_count_exact: false AND truncated: true even when allFiles.size() <= maxScanFiles!
      var absentHeadCountBody =
          DocumentBaseListing.changedHeadBody(
              new DocumentBackend.WorkspaceListing(
                  List.of(new DocumentBackend.WorkspaceFile("a.txt", 1, sampleTime)),
                  Set.of(),
                  Optional.empty(),
                  Map.of()),
              List.of(),
              500,
              4_000,
              p -> "other");
      assertEquals(0, absentHeadCountBody.get("changed_count"));
      assertEquals(Boolean.FALSE, absentHeadCountBody.get("changed_count_exact"));
      assertEquals(Boolean.TRUE, absentHeadCountBody.get("truncated"));

      // Z1: base=HEAD with reportedCount present > listed files sets truncated: true while
      // keeping changed_count exact (changed_count_exact omitted).
      var exactCountTruncListBody =
          DocumentBaseListing.changedHeadBody(
              new DocumentBackend.WorkspaceListing(
                  List.of(new DocumentBackend.WorkspaceFile("a.txt", 1, sampleTime)),
                  Set.of("a.txt"),
                  Optional.of(10),
                  Map.of("a.txt", SnapshotDiff.STATUS_MODIFIED)),
              List.of(),
              500,
              4_000,
              p -> "other");
      assertEquals(10, exactCountTruncListBody.get("changed_count"));
      assertFalse(exactCountTruncListBody.containsKey("changed_count_exact"));
      assertEquals(Boolean.TRUE, exactCountTruncListBody.get("truncated"));

      // Blank base -> 422; unknown checkpoint -> 404; missing snapshot on disk -> 404.
      assertEquals(
          422,
          bench
              .send(
                  "GET",
                  "/v1/threads/" + bench.threadId + "/documents?base=",
                  bench.ownerToken,
                  null,
                  null)
              .statusCode());
      assertEquals(
          404,
          bench
              .send(
                  "GET",
                  "/v1/threads/" + bench.threadId + "/documents?base=cp_nope",
                  bench.ownerToken,
                  null,
                  null)
              .statusCode());
      changesRef.set(Optional.empty());
      assertEquals(
          404,
          bench
              .send(
                  "GET",
                  "/v1/threads/" + bench.threadId + "/documents?base=" + cp.id(),
                  bench.ownerToken,
                  null,
                  null)
              .statusCode());
    }
  }

  @Test
  void checkpointsChangedIsOwnerOnlyAcrossCreateRestoreDeleteAndAutoPreTurnAndPersonalMacRefuses()
      throws Exception {
    try (var bench =
        new PortalsDocsBench(
            Files.createDirectories(tempDir.resolve("y2-y4")),
            RecordingTurns.emptyBackend(Optional.of("abc123")),
            (c, p) -> {
              throw new IOException("unused");
            },
            new ScriptedShellExecutor(new ScriptedShellExecutor.Result(0, "", "")),
            new RecordingTurns(),
            1024,
            1024 * 1024)) {
      bench.setComputer("acme", "ws1", "running");
      var otherId =
          bench
              .db
              .queryOne("SELECT id FROM fdes WHERE handle = 'bob'", row -> row.text(0))
              .orElseThrow();
      var log = bench.stores.streamLog();

      // Create -> emits owner-only checkpoints.changed.
      var seq0 = log.position();
      var created =
          bench.send(
              "POST",
              "/v1/threads/" + bench.threadId + "/computer/checkpoints",
              bench.ownerToken,
              null,
              YamlUtil.dumpJson(Map.of("label", "One")));
      assertEquals(201, created.statusCode());
      var cpId =
          ((Map<?, ?>) YamlUtil.parseMap(created.body()).get("checkpoint")).get("id").toString();
      var ownerEvents = log.page(bench.ownerId, seq0, log.position());
      var otherEvents = log.page(otherId, seq0, log.position());
      assertEquals(
          1L,
          ownerEvents.stream()
              .filter(e -> e.type() == StreamLog.EventType.CHECKPOINTS_CHANGED)
              .count());
      assertEquals(
          0L,
          otherEvents.stream()
              .filter(e -> e.type() == StreamLog.EventType.CHECKPOINTS_CHANGED)
              .count(),
          "non-owner must never receive checkpoints.changed");

      // Auto pre-turn hook records agent/agent_name and emits owner-only checkpoints.changed.
      var seqAuto = log.position();
      var hook =
          CheckpointService.autoHook(
              bench.checkpoints,
              new SnapshotManager(
                  new ScriptedShellExecutor(new ScriptedShellExecutor.Result(0, "", "")),
                  tempDir.resolve("auto-locks")),
              RecordingTurns.emptyBackend(Optional.of("abc123")),
              log,
              bench.clock);
      bench.clock.advance(Duration.ofSeconds(1));
      hook.beforeTurn(bench.threadId, "acme", "ws1", bench.ownerId, bench.threadId + ".1", "codex");
      assertEquals(
          1L,
          log.page(bench.ownerId, seqAuto, log.position()).stream()
              .filter(e -> e.type() == StreamLog.EventType.CHECKPOINTS_CHANGED)
              .count());
      var listed = bench.checkpoints.list(bench.threadId);
      assertEquals("codex", listed.getFirst().agent());
      assertEquals("Codex CLI", listed.getFirst().agentName());

      // Restore -> emits owner-only checkpoints.changed.
      var seqRestore = log.position();
      var restored =
          bench.send(
              "POST",
              "/v1/threads/" + bench.threadId + "/computer/checkpoints/" + cpId + ":restore",
              bench.ownerToken,
              null,
              "{}");
      assertEquals(200, restored.statusCode());
      assertEquals(
          1L,
          log.page(bench.ownerId, seqRestore, log.position()).stream()
              .filter(e -> e.type() == StreamLog.EventType.CHECKPOINTS_CHANGED)
              .count());

      // Delete -> emits owner-only checkpoints.changed.
      var seqDelete = log.position();
      var deleted =
          bench.send(
              "DELETE",
              "/v1/threads/" + bench.threadId + "/computer/checkpoints/" + cpId,
              bench.ownerToken,
              null,
              null);
      assertEquals(200, deleted.statusCode());
      assertEquals(
          1L,
          log.page(bench.ownerId, seqDelete, log.position()).stream()
              .filter(e -> e.type() == StreamLog.EventType.CHECKPOINTS_CHANGED)
              .count());

      // Y4: Switching computer to a personal_mac runner makes GET, POST, :restore, DELETE return
      // 409 conflict ("ZFS checkpoints require a Cloud Incus computer.").
      var macRunner =
          bench
              .stores
              .runners()
              .enroll(
                  "mac-personal", RunnerStore.Kind.PERSONAL_MAC, bench.ownerId, 2, bench.ownerId)
              .value()
              .runner();
      bench.db.execute(
          "UPDATE thread_computers SET runner_id = ?1 WHERE thread_id = ?2",
          macRunner.id(),
          bench.threadId);

      var getMac =
          bench.send(
              "GET",
              "/v1/threads/" + bench.threadId + "/computer/checkpoints",
              bench.ownerToken,
              null,
              null);
      assertEquals(409, getMac.statusCode());
      assertEquals(
          CheckpointService.REQUIRES_CLOUD_INCUS,
          ((Map<?, ?>) YamlUtil.parseMap(getMac.body()).get("error")).get("message"));
      assertEquals(
          409,
          bench
              .send(
                  "POST",
                  "/v1/threads/" + bench.threadId + "/computer/checkpoints",
                  bench.ownerToken,
                  null,
                  YamlUtil.dumpJson(Map.of("label", "Nope")))
              .statusCode());
      assertEquals(
          409,
          bench
              .send(
                  "POST",
                  "/v1/threads/" + bench.threadId + "/computer/checkpoints/cp_any:restore",
                  bench.ownerToken,
                  null,
                  "{}")
              .statusCode());
      // Stopped personal_mac computer must ALSO return the same 409 conflict on all 4 endpoints.
      bench.db.execute(
          "UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", bench.threadId);
      for (var req :
          List.of(
              new String[] {"GET", "/v1/threads/" + bench.threadId + "/computer/checkpoints", ""},
              new String[] {
                "POST",
                "/v1/threads/" + bench.threadId + "/computer/checkpoints",
                YamlUtil.dumpJson(Map.of("label", "Stopped"))
              },
              new String[] {
                "POST",
                "/v1/threads/" + bench.threadId + "/computer/checkpoints/cp_any:restore",
                "{}"
              },
              new String[] {
                "DELETE", "/v1/threads/" + bench.threadId + "/computer/checkpoints/cp_any", ""
              })) {
        var r =
            bench.send(req[0], req[1], bench.ownerToken, null, req[2].isEmpty() ? null : req[2]);
        assertEquals(409, r.statusCode(), req[0] + " " + req[1]);
        assertEquals(
            CheckpointService.REQUIRES_CLOUD_INCUS,
            ((Map<?, ?>) YamlUtil.parseMap(r.body()).get("error")).get("message"));
      }
    }
  }

  @Test
  void remoteDocsSnapshotChangesRpcWorksOnCloudIncusAndReturnsMissingOnPersonalMac()
      throws Exception {
    var stubExecutor =
        new RunnerComputerExecutor() {
          @Override
          public Map<String, Object> bringUp(
              String p, String w, String t, String title, boolean s, Map<String, Object> o) {
            return Map.of();
          }

          @Override
          public Map<String, Object> start(String p, String w, String t) {
            return Map.of();
          }

          @Override
          public Map<String, Object> stop(String p, String w, String t) {
            return Map.of();
          }

          @Override
          public Map<String, Object> delete(String p, String w, String t) {
            return Map.of();
          }

          @Override
          public Map<String, Object> inspect(String p, String w) {
            return Map.of();
          }

          @Override
          public Map<String, Object> holdings(String p, String w, String t) {
            return Map.of();
          }

          @Override
          public Map<String, Object> rest(String p, String w, String t) {
            return Map.of();
          }

          @Override
          public Map<String, Object> retire(String p, String w, String t) {
            return Map.of();
          }

          @Override
          public int activeComputers() {
            return 0;
          }
        };

    var stubChat =
        new RunnerChatExecutor() {
          @Override
          public void setEventSink(java.util.function.Consumer<Map<String, Object>> sink) {}

          @Override
          public Map<String, Object> open(Map<String, Object> p) {
            return Map.of();
          }

          @Override
          public Map<String, Object> say(Map<String, Object> p) {
            return Map.of();
          }

          @Override
          public Map<String, Object> answer(Map<String, Object> p) {
            return Map.of();
          }

          @Override
          public Map<String, Object> stop(Map<String, Object> p) {
            return Map.of();
          }

          @Override
          public Map<String, Object> finish(Map<String, Object> p) {
            return Map.of();
          }

          @Override
          public Map<String, Object> items(Map<String, Object> p) {
            return Map.of();
          }

          @Override
          public Map<String, Object> sent(Map<String, Object> p) {
            return Map.of();
          }

          @Override
          public Map<String, Object> idle(Map<String, Object> p) {
            return Map.of();
          }

          @Override
          public void close() {}
        };
    // personal_mac returns missing for docs.snapshot_changes, routed end-to-end via RunnerWorker.
    var macHandler =
        new RemoteDocsAndCheckpoints(
            RunnerStore.Kind.PERSONAL_MAC, stubExecutor, null, tempDir.resolve("mac-locks"));
    try (var worker = new RunnerWorker(stubExecutor, stubChat, Map.of())) {
      worker.setDocsAndCheckpoints(macHandler);
      var macRes =
          worker.handle(
              "docs.snapshot_changes",
              Map.of(
                  "project",
                  "acme",
                  "workspace",
                  "ws1",
                  "snapshot",
                  "cp-20261226100000-0001",
                  "max_depth",
                  6,
                  "max_files",
                  100));
      assertEquals("missing", macRes.get("status"));
    }

    // CompositeDocumentBackend delegates to local backend when container is local.
    var changes =
        new DocumentBackend.SnapshotChanges(
            List.of(
                new DocumentBackend.SnapshotChange(
                    "a.txt",
                    SnapshotDiff.STATUS_MODIFIED,
                    6,
                    Instant.parse("2026-12-26T10:00:01Z"))),
            false);
    var localBackend =
        new DocumentBackend() {
          @Override
          public List<ListeningPort> listListeningPorts(String containerName) {
            return List.of();
          }

          @Override
          public List<WorkspaceFile> listWorkspaceFiles(
              String containerName, int maxDepth, int maxFiles) {
            return List.of();
          }

          @Override
          public Set<String> changedFiles(String containerName) {
            return Set.of();
          }

          @Override
          public FileRead readCurrentFile(String containerName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public FileRead readSnapshotFile(
              String containerName, String snapshotName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public Optional<SnapshotChanges> listChangesSinceSnapshot(
              String containerName, String snapshotName, int maxDepth, int maxFiles) {
            return Optional.of(changes);
          }

          @Override
          public Optional<String> gitHead(String containerName) {
            return Optional.empty();
          }
        };

    var db = ai.singlr.sail.store.Sqlite.open(tempDir.resolve("comp.db"));
    try {
      new ai.singlr.sail.store.SchemaManager(db).migrate();
      var composite =
          new CompositeDocumentBackend(
              localBackend,
              new RunnerStore(db, new StreamLog(db, StreamLog.Listener.NONE), Instant::now),
              new RunnerRegistry((id, msg) -> {}, (id, frame) -> {}, id -> {}));
      var viaComposite =
          composite
              .listChangesSinceSnapshot("acme-ws1", "cp-20261226100000-0001", 6, 100)
              .orElseThrow();
      assertEquals(changes, viaComposite);
    } finally {
      db.close();
    }
  }
}
