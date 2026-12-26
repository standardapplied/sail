/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;

/**
 * Records Section W ({@code W1}–{@code W8}: connector {@code foundations.changed}, {@code GET
 * /v1/me/skills}, draining runner, thread documents list & {@code ?q=} search, checkpoints CRUD /
 * restore / refusals & diffs, computer {@code ended} reason, and remote-runner {@code
 * computer.changed}) {@code wire-next/} goldens appended after pre-existing goldens so earlier
 * synthetic IDs never shift.
 */
final class WPhoneEngineeringWireGoldens {

  private static final Instant AT = Instant.parse("2026-11-11T09:00:00.656Z");
  private static final Duration WAIT = Duration.ofSeconds(10);

  private WPhoneEngineeringWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    recordConnectorChanged(dir.resolve("w1-connector"), recorder, adaPin);
    recordPersonalSkillsAndDrainingRunner(recorder, adaPin, bobPin);
    recordDocumentsCheckpointsAndDiffs(dir.resolve("w5-w6-docs-cp"), recorder, adaPin, bobPin);
    recordComputerEndedAndRemoteRunnerChanged(dir.resolve("w7-w8-computer"), recorder, adaPin);
  }

  /** W1: live SSE {@code foundations.changed} with {@code kind: "connector"}. */
  private static void recordConnectorChanged(
      Path dir, WireGoldensTest.Recorder recorder, String adaPin) throws Exception {
    Files.createDirectories(dir);
    var clock = new ManualClock(AT, Duration.ofMinutes(1));
    var secrets = IntegrationSecrets.at(dir.resolve("secrets.key"));
    try (var fixture =
        ConnectorsApiAndOAuthTest.startConnectorFixture(
            clock,
            stores ->
                new SailApiServer.Connectors(
                    new OAuthAppStore(stores.db(), secrets, stores.clock()),
                    new ConnectorStore(stores.db(), secrets, stores.clock()),
                    new OAuthTokenClient(stores.clock()),
                    new PendingOAuthStore(stores.clock()),
                    "https://sail.example.com"))) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      try (var live = fixture.openStream("/v1/stream", ada.token())) {
        live.live(WAIT);
        var created =
            fixture.send(
                "POST",
                "/v1/connectors",
                ada.token(),
                Map.of(
                    "slug",
                    "stripe-billing",
                    "name",
                    "Stripe Billing",
                    "provider",
                    "http_api",
                    "config",
                    Map.of(
                        "allowed_hosts",
                        List.of("api.stripe.com"),
                        "auth_header",
                        "Authorization",
                        "auth_scheme",
                        "Bearer"),
                    "credentials",
                    Map.of("token", "sk_live_test")));
        assertEquals(201, created.statusCode(), created.body());
        var frame = nextOfType(live, "foundations.changed");
        assertEquals("connector", ((Map<?, ?>) frame.json().get("object")).get("kind"));
        recorder.recordFrame("stream-foundations-changed-connector", frame);
      }
    }
  }

  /** W2 ({@code GET /v1/me/skills}) and W3 (draining runner on {@code GET /v1/runners}). */
  private static void recordPersonalSkillsAndDrainingRunner(
      WireGoldensTest.Recorder recorder, String adaPin, String bobPin) throws Exception {
    var clock = new ManualClock(AT, Duration.ofMinutes(1));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");

      // W2: empty personal skills list, then populated with updated_by_name (W4).
      recorder.record(fixture::send, "me-skills-empty", "GET", "/v1/me/skills", bob.token(), null);
      var createdSkill =
          fixture.send(
              "POST",
              "/v1/me/skills",
              bob.token(),
              Map.of(
                  "slug",
                  "pr-checklist",
                  "name",
                  "PR Checklist",
                  "description",
                  "Personal review checks before merging.",
                  "content_md",
                  "Verify tests, query plans, and wire compatibility."));
      assertEquals(201, createdSkill.statusCode(), createdSkill.body());
      recorder.record(fixture::send, "me-skills", "GET", "/v1/me/skills", bob.token(), null);

      // W3: GET /v1/runners showing a draining runner alongside an online runner.
      var enrolled =
          fixture.send(
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "cloud-eu-2", "kind", "cloud_incus", "max_computers", 8));
      assertEquals(201, enrolled.statusCode(), enrolled.body());
      @SuppressWarnings("unchecked")
      var runnerId =
          ((Map<String, Object>) YamlUtil.parseMap(enrolled.body()).get("runner"))
              .get("id")
              .toString();
      recorder.pinId(runnerId, "run_00000000000070008000000000000010");
      var runnerStore = new RunnerStore(fixture.db(), fixture.stores().streamLog(), clock);
      runnerStore.markOnline(runnerId, "linux", "x86_64", "{}", 2);
      runnerStore.markDraining(runnerId);
      recorder.record(fixture::send, "runners-draining", "GET", "/v1/runners", ada.token(), null);
    }
  }

  /** W5 (documents list + {@code ?q=} search) and W6 (checkpoints CRUD/restore/refusals + diff). */
  private static void recordDocumentsCheckpointsAndDiffs(
      Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin) throws Exception {
    Files.createDirectories(dir);
    var modifiedAt = Instant.parse("2026-11-11T08:55:00.000Z");
    var files =
        List.of(
            new DocumentBackend.WorkspaceFile("README.md", 128, modifiedAt),
            new DocumentBackend.WorkspaceFile("docs/app-guide.md", 512, modifiedAt),
            new DocumentBackend.WorkspaceFile("src/App.swift", 240, modifiedAt),
            new DocumentBackend.WorkspaceFile("src/AppTests.swift", 190, modifiedAt),
            new DocumentBackend.WorkspaceFile("data/huge.txt", 3_000_000L, modifiedAt));
    var changedPaths = Set.of("src/App.swift");
    var headSrc = "import Foundation\nlet version = 1\nlet appName = \"Sail\"\n";
    var currentSrc =
        "import Foundation\nlet version = 2\nlet appName = \"Sail\"\nlet interactive = true\n";

    var backend =
        new DocumentBackend() {
          @Override
          public List<ListeningPort> listListeningPorts(String containerName) {
            return List.of();
          }

          @Override
          public List<WorkspaceFile> listWorkspaceFiles(
              String containerName, int maxDepth, int maxFiles) {
            return files;
          }

          @Override
          public Set<String> changedFiles(String containerName) {
            return changedPaths;
          }

          @Override
          public Optional<Integer> changedFileCount(String containerName) {
            return Optional.of(changedPaths.size());
          }

          @Override
          public FileRead readCurrentFile(String containerName, String relativePath, int maxBytes) {
            if ("src/App.swift".equals(relativePath)) {
              return new FileRead.Present(currentSrc.getBytes(StandardCharsets.UTF_8));
            }
            if ("data/huge.txt".equals(relativePath)) {
              return new FileRead.TooLarge(3_000_000L);
            }
            return new FileRead.Missing();
          }

          @Override
          public FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes) {
            if ("src/App.swift".equals(relativePath)) {
              return new FileRead.Present(headSrc.getBytes(StandardCharsets.UTF_8));
            }
            if ("data/huge.txt".equals(relativePath)) {
              return new FileRead.Missing();
            }
            return new FileRead.Missing();
          }

          @Override
          public FileRead readSnapshotFile(
              String containerName, String snapshotName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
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
      customTurns.onInterrupt = bench::closeTurn;
      recorder.pinId(new DatabaseCatalog(bench.db).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.ownerId, adaPin);
      recorder.canonicalId(bench.threadId);
      bench.setComputer("acme", "ws1", "running");

      WireGoldensTest.Sender sender =
          (method, path, token, body) ->
              bench.send(method, path, token, null, body == null ? null : YamlUtil.dumpJson(body));

      // W6: create checkpoint, list checkpoints, non-owner 403, missing 404.
      var createdCp =
          recorder.record(
              sender,
              "thread-checkpoint-created",
              "POST",
              "/v1/threads/" + bench.threadId + "/computer/checkpoints",
              bench.ownerToken,
              Map.of("label", "Before widget refactor"));
      var cpId = ((Map<?, ?>) createdCp.get("checkpoint")).get("id").toString();
      assertNotNull(cpId);

      recorder.record(
          sender,
          "thread-checkpoints",
          "GET",
          "/v1/threads/" + bench.threadId + "/computer/checkpoints",
          bench.ownerToken,
          null);

      recorder.record(
          sender,
          "refusal-checkpoint-not-owner",
          "GET",
          "/v1/threads/" + bench.threadId + "/computer/checkpoints",
          bench.otherToken,
          null);

      recorder.record(
          sender,
          "refusal-checkpoint-not-found",
          "DELETE",
          "/v1/threads/" + bench.threadId + "/computer/checkpoints/cp_missing",
          bench.ownerToken,
          null);

      // W5: documents list (changed files first + latest_checkpoint) and ?q= search (capped).
      recorder.record(
          sender,
          "thread-documents",
          "GET",
          "/v1/threads/" + bench.threadId + "/documents",
          bench.ownerToken,
          null);

      recorder.record(
          sender,
          "thread-documents-search",
          "GET",
          "/v1/threads/" + bench.threadId + "/documents?q=app&limit=2",
          bench.ownerToken,
          null);

      // W6: diff with hunks + diff over 2 MiB size cap (413).
      recorder.record(
          sender,
          "thread-document-diff",
          "GET",
          "/v1/threads/" + bench.threadId + "/documents/diff?path=src/App.swift",
          bench.ownerToken,
          null);

      recorder.record(
          sender,
          "refusal-document-diff-too-large",
          "GET",
          "/v1/threads/" + bench.threadId + "/documents/diff?path=data/huge.txt",
          bench.ownerToken,
          null);

      // W6: restore without interrupt (idle), turn_open refusal, restore with interrupt=true,
      // delete, and workspace_stopped refusal.
      recorder.record(
          sender,
          "thread-checkpoint-restored",
          "POST",
          "/v1/threads/" + bench.threadId + "/computer/checkpoints/" + cpId + ":restore",
          bench.ownerToken,
          Map.of());

      bench.openTurn();
      recorder.record(
          sender,
          "refusal-checkpoint-turn-open",
          "POST",
          "/v1/threads/" + bench.threadId + "/computer/checkpoints/" + cpId + ":restore",
          bench.ownerToken,
          Map.of());

      recorder.record(
          sender,
          "thread-checkpoint-restored-interrupt",
          "POST",
          "/v1/threads/" + bench.threadId + "/computer/checkpoints/" + cpId + ":restore",
          bench.ownerToken,
          Map.of("interrupt", true));

      recorder.record(
          sender,
          "thread-checkpoint-deleted",
          "DELETE",
          "/v1/threads/" + bench.threadId + "/computer/checkpoints/" + cpId,
          bench.ownerToken,
          null);

      bench.setComputer("acme", "ws1", "stopped");
      recorder.record(
          sender,
          "refusal-checkpoint-not-running",
          "POST",
          "/v1/threads/" + bench.threadId + "/computer/checkpoints",
          bench.ownerToken,
          Map.of("label", "While stopped"));
    }
  }

  /**
   * W7 ({@code ended} reason on {@code GET /v1/threads/{t}/computer}) and W8 ({@code
   * computer.changed} carrying {@code runner_id}, {@code runner_name}, {@code runner_kind}).
   */
  private static void recordComputerEndedAndRemoteRunnerChanged(
      Path dir, WireGoldensTest.Recorder recorder, String adaPin) throws Exception {
    Files.createDirectories(dir);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(
          new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.samId, adaPin);
      bench.computers.readiness = new ComputerMaker.Ready("v2");
      var sam = http.tokenFor("sam");
      var chId = bench.acmeChannel.id();
      recorder.canonicalId(chId);

      var threadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "thr-w7-w8",
                              "title",
                              "Studio mini build",
                              "text",
                              "Build on studio-mini"))
                      .body())
              .get("id")
              .toString();

      var enrolled =
          http.send(
              "POST",
              "/v1/runners/enroll",
              sam,
              Map.of("name", "studio-mini", "kind", "personal_mac", "max_computers", 4));
      assertEquals(201, enrolled.statusCode(), enrolled.body());
      @SuppressWarnings("unchecked")
      var runnerId =
          ((Map<String, Object>) YamlUtil.parseMap(enrolled.body()).get("runner"))
              .get("id")
              .toString();
      recorder.pinId(runnerId, "run_00000000000070008000000000000011");

      // Start computer through the real HTTP flow, assign studio-mini runner, then trigger a stop
      // that fails so GET /computer carries ended: { verb: "stop", reason: "..." } AND
      // computer.changed carries runner_id / runner_name / runner_kind!
      var startResp = http.send("POST", "/v1/threads/" + threadId + "/computer:start", sam, null);
      assertEquals(202, startResp.statusCode(), startResp.body());
      bench.executor.quiesce();
      bench
          .stores
          .db()
          .execute(
              "UPDATE thread_computers SET runner_id = ?1, state = 'starting', attempt = 2"
                  + " WHERE thread_id = ?2",
              runnerId,
              threadId);

      // W8: computer.changed carrying runner_id, runner_name ("studio-mini"), runner_kind.
      try (var live = http.openStream("/v1/stream", sam)) {
        live.live(WAIT);
        bench.stores.computers().ran(threadId, 2L, "v2");
        var changed = nextOfType(live, "computer.changed");
        var computerObj = (Map<?, ?>) changed.json().get("object");
        assertEquals("studio-mini", computerObj.get("runner_name"));
        recorder.recordFrame("stream-computer-changed-remote-runner", changed);
      }

      // W7: GET /v1/threads/{t}/computer after a stop that left it running because a turn opened
      // before the queued stop executed (real ComputerEnds flow).
      bench.executor.hold();
      var stopResp = http.send("POST", "/v1/threads/" + threadId + "/computer:stop", sam, null);
      assertEquals(202, stopResp.statusCode(), stopResp.body());
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_turns"
                  + " (thread_id, turn, agent, session, handed_from, handed_to, since)"
                  + " VALUES (?1, 1, 'claude-code', 'sess-w7', 0, 1, ?2)",
              threadId,
              bench.stores.clock().instant());
      bench.executor.release();
      bench.executor.quiesce();
      var endedResp =
          recorder.record(
              http::send,
              "thread-computer-ended",
              "GET",
              "/v1/threads/" + threadId + "/computer",
              sam,
              null);
      assertNotNull(endedResp.get("ended"), "thread-computer-ended must carry ended: " + endedResp);
      assertEquals("studio-mini", endedResp.get("runner_name"));
    }
  }

  private static MessagingServerFixture.SseFrame nextOfType(
      MessagingServerFixture.SseStream stream, String type) throws Exception {
    for (var i = 0; i < 16; i++) {
      var frame = stream.nextFrame(WAIT);
      if (type.equals(frame.json().get("type"))) {
        return frame;
      }
    }
    throw new AssertionError("Did not receive SSE frame of type " + type);
  }
}
