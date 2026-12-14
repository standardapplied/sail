/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.store.CheckpointStore;
import java.io.IOException;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Instant;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class DocumentDiffApiTest {

  @TempDir Path tempDir;

  private PortalsDocsBench bench;
  private Map<String, byte[]> currentFiles;
  private Map<String, byte[]> headFiles;
  private Map<String, Map<String, byte[]>> snapshotFiles;
  private List<DocumentBackend.WorkspaceFile> listedFiles;
  private AtomicReference<Exception> backendError;

  @BeforeEach
  void setUp() throws Exception {
    currentFiles = new HashMap<>();
    headFiles = new HashMap<>();
    snapshotFiles = new HashMap<>();
    backendError = new AtomicReference<>();
    var ts = Instant.parse("2026-12-14T21:00:00Z");
    listedFiles =
        List.of(
            new DocumentBackend.WorkspaceFile("README.md", 120, ts),
            new DocumentBackend.WorkspaceFile("docs/report.pdf", 400, ts),
            new DocumentBackend.WorkspaceFile("docs/spec.docx", 500, ts),
            new DocumentBackend.WorkspaceFile("data/metrics.csv", 80, ts),
            new DocumentBackend.WorkspaceFile("web/index.html", 90, ts),
            new DocumentBackend.WorkspaceFile("src/App.java", 300, ts),
            new DocumentBackend.WorkspaceFile("Dockerfile", 40, ts),
            new DocumentBackend.WorkspaceFile("assets/blob.bin", 64, ts),
            new DocumentBackend.WorkspaceFile("NOTES", 10, ts));

    DocumentBackend backend =
        new DocumentBackend() {
          @Override
          public List<ListeningPort> listListeningPorts(String containerName) {
            return List.of();
          }

          @Override
          public List<WorkspaceFile> listWorkspaceFiles(
              String containerName, int maxDepth, int maxFiles)
              throws IOException, InterruptedException {
            rethrowIfSet();
            return listedFiles;
          }

          @Override
          public FileRead readCurrentFile(String containerName, String relativePath, int maxBytes)
              throws IOException, InterruptedException {
            return readFrom(currentFiles, relativePath, maxBytes);
          }

          @Override
          public FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes)
              throws IOException, InterruptedException {
            return readFrom(headFiles, relativePath, maxBytes);
          }

          @Override
          public FileRead readSnapshotFile(
              String containerName, String snapshotName, String relativePath, int maxBytes)
              throws IOException, InterruptedException {
            return readFrom(
                snapshotFiles.getOrDefault(snapshotName, Map.of()), relativePath, maxBytes);
          }

          @Override
          public Optional<String> gitHead(String containerName) {
            return Optional.empty();
          }

          private FileRead readFrom(Map<String, byte[]> store, String path, int maxBytes)
              throws IOException, InterruptedException {
            rethrowIfSet();
            var data = store.get(path);
            if (data == null) {
              return new FileRead.Missing();
            }
            if (data.length > maxBytes) {
              return new FileRead.TooLarge(data.length);
            }
            return new FileRead.Present(data);
          }

          private void rethrowIfSet() throws IOException, InterruptedException {
            var err = backendError.get();
            if (err instanceof IOException io) {
              throw io;
            }
            if (err instanceof InterruptedException ie) {
              throw ie;
            }
          }
        };

    bench =
        new PortalsDocsBench(
            tempDir,
            backend,
            (c, p) -> {
              throw new IOException("unused");
            },
            new ScriptedShellExecutor(),
            null,
            1024,
            512);
    bench.setComputer("acme", "ws1", "running");
  }

  @AfterEach
  void tearDown() {
    if (bench != null) {
      bench.close();
    }
  }

  @Test
  void listsDocumentsWithClassifiedKindsAndOptionalLatestCheckpoint() throws Exception {
    var url = "/v1/threads/" + bench.threadId + "/documents";
    var first = bench.send("GET", url, bench.ownerToken, null, null);
    assertEquals(200, first.statusCode());
    assertNotNull(first.headers().firstValue("Seq").orElse(null));
    var body1 = PortalsDocsBench.json(first);
    assertFalse(body1.containsKey("latest_checkpoint"));
    @SuppressWarnings("unchecked")
    var docs = (List<Map<String, Object>>) body1.get("documents");
    var kinds = docs.stream().map(d -> (String) d.get("kind")).toList();
    assertEquals(
        List.of("markdown", "pdf", "docx", "table", "html", "code", "code", "other", "other"),
        kinds);

    var cp =
        bench.checkpoints.insert(
            bench.threadId,
            "cp-20261214220000-abcdef12",
            CheckpointStore.Kind.MANUAL,
            "v1",
            "sha1",
            null,
            bench.ownerId);
    var second = bench.send("GET", url, bench.ownerToken, null, null);
    assertEquals(200, second.statusCode());
    @SuppressWarnings("unchecked")
    var latest = (Map<String, Object>) PortalsDocsBench.json(second).get("latest_checkpoint");
    assertEquals(cp.id(), latest.get("id"));

    assertEquals(403, bench.send("GET", url, bench.adminToken, null, null).statusCode());
    assertEquals(403, bench.send("GET", url, bench.otherToken, null, null).statusCode());

    backendError.set(new IOException("find failed"));
    assertEquals(500, bench.send("GET", url, bench.ownerToken, null, null).statusCode());
    backendError.set(new InterruptedException("interrupted"));
    assertEquals(500, bench.send("GET", url, bench.ownerToken, null, null).statusCode());
    backendError.set(null);

    bench.turns.holds = false;
    assertEquals(409, bench.send("GET", url, bench.ownerToken, null, null).statusCode());
    bench.turns.holds = true;

    bench.setComputer("acme", "ws1", "stopped");
    assertEquals(409, bench.send("GET", url, bench.ownerToken, null, null).statusCode());
  }

  @Test
  void computesDiffForModifiedAddedDeletedUnchangedBinaryAndCheckpointBaseline() throws Exception {
    headFiles.put("docs/plan.md", "alpha\nbeta\ngamma\n".getBytes(StandardCharsets.UTF_8));
    currentFiles.put("docs/plan.md", "alpha\nbeta-v2\ngamma\n".getBytes(StandardCharsets.UTF_8));
    currentFiles.put("docs/new.md", "brand new\n".getBytes(StandardCharsets.UTF_8));
    headFiles.put("docs/old.md", "removed\n".getBytes(StandardCharsets.UTF_8));
    headFiles.put("docs/same.md", "same\n".getBytes(StandardCharsets.UTF_8));
    currentFiles.put("docs/same.md", "same\n".getBytes(StandardCharsets.UTF_8));
    headFiles.put("docs/report.pdf", new byte[] {0x25, 0x50, 0x00, 0x01});
    currentFiles.put("docs/report.pdf", new byte[] {0x25, 0x50, 0x00, 0x02});
    currentFiles.put("docs/huge.md", "a".repeat(600).getBytes(StandardCharsets.UTF_8));

    var baseUrl = "/v1/threads/" + bench.threadId + "/documents/diff";

    var modified = bench.send("GET", baseUrl + "?path=docs/plan.md", bench.ownerToken, null, null);
    assertEquals(200, modified.statusCode());
    assertNotNull(modified.headers().firstValue("Seq").orElse(null));
    var modBody = PortalsDocsBench.json(modified);
    assertEquals("modified", modBody.get("status"));
    assertEquals(false, modBody.get("binary"));
    assertEquals(true, modBody.get("changed"));
    assertEquals(1, modBody.get("additions"));
    assertEquals(1, modBody.get("deletions"));
    @SuppressWarnings("unchecked")
    var hunks = (List<Map<String, Object>>) modBody.get("hunks");
    assertEquals(1, hunks.size());
    assertTrue(((String) modBody.get("unified")).contains("-beta\n+beta-v2\n"));

    var added =
        bench.send("GET", baseUrl + "?path=docs/new.md&base=HEAD", bench.ownerToken, null, null);
    assertEquals(200, added.statusCode());
    assertEquals("added", PortalsDocsBench.json(added).get("status"));

    var deleted = bench.send("GET", baseUrl + "?path=docs/old.md", bench.ownerToken, null, null);
    assertEquals(200, deleted.statusCode());
    assertEquals("deleted", PortalsDocsBench.json(deleted).get("status"));

    var unchanged = bench.send("GET", baseUrl + "?path=docs/same.md", bench.ownerToken, null, null);
    assertEquals(200, unchanged.statusCode());
    var sameBody = PortalsDocsBench.json(unchanged);
    assertEquals("unchanged", sameBody.get("status"));
    assertEquals(false, sameBody.get("changed"));
    assertEquals(List.of(), sameBody.get("hunks"));

    var binary = bench.send("GET", baseUrl + "?path=docs/report.pdf", bench.ownerToken, null, null);
    assertEquals(200, binary.statusCode());
    var binBody = PortalsDocsBench.json(binary);
    assertEquals(true, binBody.get("binary"));
    assertEquals(true, binBody.get("changed"));
    assertEquals(List.of(), binBody.get("hunks"));
    assertEquals("", binBody.get("unified"));

    var cp =
        bench.checkpoints.insert(
            bench.threadId,
            "cp-snap-1",
            CheckpointStore.Kind.MANUAL,
            "v1",
            null,
            null,
            bench.ownerId);
    snapshotFiles.put(
        "cp-snap-1",
        Map.of("docs/plan.md", "alpha\nfrom-snap\ngamma\n".getBytes(StandardCharsets.UTF_8)));
    var vsSnap =
        bench.send(
            "GET", baseUrl + "?path=docs/plan.md&base=" + cp.id(), bench.ownerToken, null, null);
    assertEquals(200, vsSnap.statusCode());
    assertTrue(
        ((String) PortalsDocsBench.json(vsSnap).get("unified")).contains("-from-snap\n+beta-v2\n"));

    assertEquals(
        413,
        bench
            .send("GET", baseUrl + "?path=docs/huge.md", bench.ownerToken, null, null)
            .statusCode());
    assertEquals(
        404,
        bench
            .send("GET", baseUrl + "?path=docs/nowhere.md", bench.ownerToken, null, null)
            .statusCode());
    assertEquals(
        404,
        bench
            .send("GET", baseUrl + "?path=docs/plan.md&base=cp_nope", bench.ownerToken, null, null)
            .statusCode());
    backendError.set(new IOException("read failed"));
    assertEquals(
        500,
        bench
            .send("GET", baseUrl + "?path=docs/plan.md", bench.ownerToken, null, null)
            .statusCode());
  }

  @Test
  void rejectsPathTraversalInvalidPathsAndNonOwners() throws Exception {
    var baseUrl = "/v1/threads/" + bench.threadId + "/documents/diff";
    for (var bad :
        List.of(
            "../etc/passwd",
            "docs/../../etc/passwd",
            "/etc/passwd",
            "docs\\secret",
            "docs/./a.md",
            "docs//a.md",
            "docs/bad\u0000name.md",
            "a".repeat(1025))) {
      var encoded = URLEncoder.encode(bad, StandardCharsets.UTF_8);
      assertEquals(
          422,
          bench
              .send("GET", baseUrl + "?path=" + encoded, bench.ownerToken, null, null)
              .statusCode(),
          "expected 422 for path: " + bad);
    }
    assertEquals(422, bench.send("GET", baseUrl, bench.ownerToken, null, null).statusCode());
    assertEquals(
        403,
        bench
            .send("GET", baseUrl + "?path=docs/plan.md", bench.adminToken, null, null)
            .statusCode());
    assertEquals(
        403,
        bench
            .send("GET", baseUrl + "?path=docs/plan.md", bench.otherToken, null, null)
            .statusCode());
  }
}
