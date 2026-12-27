/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.SnapshotDiff;
import ai.singlr.sail.store.CheckpointStore;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.StreamLog;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;

/**
 * Records Section Y ({@code Y1–Y5}: {@code GET /v1/threads/{t}/documents?base=<checkpoint_id>},
 * personal {@code checkpoints.changed} stream frame, {@code auto_pre_turn} checkpoint rows with
 * {@code agent}/{@code agent_name}, {@code GET /v1/threads/{t}/computer/checkpoints} 409 on {@code
 * personal_mac}, and refused {@code POST /v1/channels} 409/422) {@code wire-next/} goldens for
 * {@link WireGoldensTest}.
 */
final class YKeptPointsWireGoldens {

  private YKeptPointsWireGoldens() {}

  static void record(
      Path dir,
      MessagingServerFixture fixture,
      WireGoldensTest.Recorder recorder,
      MessagingServerFixture.Caller ada,
      String adaPin)
      throws Exception {
    // Y5: POST /v1/channels 409 (name taken) and 422 (name breaks the rule).
    recorder.record(
        fixture::send,
        "refusal-channel-create-taken",
        "POST",
        "/v1/channels",
        ada.token(),
        Map.of("client_id", "ch-app-dup", "name", "app"));
    recorder.record(
        fixture::send,
        "refusal-channel-create-invalid",
        "POST",
        "/v1/channels",
        ada.token(),
        Map.of("client_id", "ch-bad-name", "name", "Bad Name!"));

    Files.createDirectories(dir);
    var modifiedAt = Instant.parse("2026-11-11T08:55:00.000Z");
    var truncatedSnapshotChanges =
        new DocumentBackend.SnapshotChanges(
            List.of(
                new DocumentBackend.SnapshotChange(
                    "docs/release-notes.md", SnapshotDiff.STATUS_ADDED, 312, modifiedAt),
                new DocumentBackend.SnapshotChange(
                    "src/App.swift", SnapshotDiff.STATUS_MODIFIED, 240, modifiedAt)),
            true);
    var snapshotChanges =
        new DocumentBackend.SnapshotChanges(
            List.of(
                new DocumentBackend.SnapshotChange(
                    "docs/release-notes.md", SnapshotDiff.STATUS_ADDED, 312, modifiedAt),
                new DocumentBackend.SnapshotChange(
                    "src/App.swift", SnapshotDiff.STATUS_MODIFIED, 240, modifiedAt),
                new DocumentBackend.SnapshotChange(
                    "src/Legacy.swift", SnapshotDiff.STATUS_DELETED, 180, modifiedAt)),
            false);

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
                new WorkspaceFile("docs/release-notes.md", 312, modifiedAt),
                new WorkspaceFile("src/App.swift", 240, modifiedAt));
          }

          @Override
          public Set<String> changedFiles(String containerName) {
            return Set.of("docs/release-notes.md", "src/App.swift");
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
            if ("cp-20261214220001-0000beef".equals(snapshotName)) {
              return Optional.of(truncatedSnapshotChanges);
            }
            return Optional.of(snapshotChanges);
          }

          @Override
          public Optional<String> gitHead(String containerName) {
            return Optional.of("a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2");
          }
        };

    var customTurns = new RecordingTurns();
    try (var bench =
        new PortalsDocsBench(
            dir,
            backend,
            (c, p) -> {
              throw new IOException("unused");
            },
            new ScriptedShellExecutor(new ScriptedShellExecutor.Result(0, "", "")),
            customTurns,
            1024,
            2 * 1024 * 1024)) {
      recorder.pinId(new DatabaseCatalog(bench.db).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.ownerId, adaPin);
      recorder.canonicalId(bench.threadId);
      bench.setComputer("acme", "ws1", "running");

      WireGoldensTest.Sender sender =
          (method, path, token, body) ->
              bench.send(method, path, token, null, body == null ? null : YamlUtil.dumpJson(body));

      // Record Y2 (stream-checkpoints-changed.json) while creating a manual checkpoint.
      var beforeSeq = bench.stores.streamLog().position();
      var created =
          bench.send(
              "POST",
              "/v1/threads/" + bench.threadId + "/computer/checkpoints",
              bench.ownerToken,
              null,
              YamlUtil.dumpJson(Map.of("label", "Before refactor")));
      assertEquals(201, created.statusCode());
      var cpId =
          ((Map<?, ?>) YamlUtil.parseMap(created.body()).get("checkpoint")).get("id").toString();
      assertNotNull(cpId);
      recorder.canonicalId(cpId);

      var cpEvent =
          bench
              .stores
              .streamLog()
              .page(bench.ownerId, beforeSeq, bench.stores.streamLog().position())
              .stream()
              .filter(e -> e.type() == StreamLog.EventType.CHECKPOINTS_CHANGED)
              .findFirst()
              .orElseThrow();
      var eventFrame = new java.util.LinkedHashMap<String, Object>();
      eventFrame.put("event", "change");
      eventFrame.put("id", cpEvent.seq());
      eventFrame.put("data", YamlUtil.parseMap(cpEvent.payload()));
      recorder.recordDocument("stream-checkpoints-changed", eventFrame);

      // Y1: GET /v1/threads/{t}/documents?base=<cpId>
      var baseBody =
          recorder.record(
              sender,
              "thread-documents-base-checkpoint",
              "GET",
              "/v1/threads/" + bench.threadId + "/documents?base=" + cpId,
              bench.ownerToken,
              null);
      assertEquals(3, baseBody.get("changed_count"));

      // Y3: auto_pre_turn checkpoint carrying agent + agent_name alongside manual checkpoint.
      bench.clock.advance(Duration.ofSeconds(1));
      var autoCp =
          bench.checkpoints.insert(
              bench.threadId,
              "cp-20261214220001-0000beef",
              CheckpointStore.Kind.AUTO_PRE_TURN,
              "",
              "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2",
              bench.threadId + ".1",
              "claude-code",
              bench.ownerId);
      recorder.canonicalId(autoCp.id());

      recorder.record(
          sender,
          "thread-checkpoints-auto-agent",
          "GET",
          "/v1/threads/" + bench.threadId + "/computer/checkpoints",
          bench.ownerToken,
          null);

      // Z1: GET /v1/threads/{t}/documents?base=<autoCpId> when the workspace/snapshot scan hit
      // its cap, reporting changed_count_exact: false alongside truncated: true.
      var truncatedBody =
          recorder.record(
              sender,
              "thread-documents-base-checkpoint-truncated",
              "GET",
              "/v1/threads/" + bench.threadId + "/documents?base=" + autoCp.id(),
              bench.ownerToken,
              null);
      assertEquals(2, truncatedBody.get("changed_count"));
      assertEquals(Boolean.FALSE, truncatedBody.get("changed_count_exact"));
      assertEquals(Boolean.TRUE, truncatedBody.get("truncated"));

      // Y4: personal_mac computer refuses GET /v1/threads/{t}/computer/checkpoints with 409.
      var macRunner =
          bench
              .stores
              .runners()
              .enroll(
                  "uday-macbook", RunnerStore.Kind.PERSONAL_MAC, bench.ownerId, 2, bench.ownerId)
              .value()
              .runner();
      bench.db.execute(
          "UPDATE thread_computers SET runner_id = ?1 WHERE thread_id = ?2",
          macRunner.id(),
          bench.threadId);

      recorder.record(
          sender,
          "refusal-checkpoints-personal-mac",
          "GET",
          "/v1/threads/" + bench.threadId + "/computer/checkpoints",
          bench.ownerToken,
          null);
    }
  }
}
