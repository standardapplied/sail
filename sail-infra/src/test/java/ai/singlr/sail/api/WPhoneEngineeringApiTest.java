/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.GitPorcelainParser;
import ai.singlr.sail.engine.IncusDocumentBackend;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Focused backend & API coverage for W3 (draining runner), W4 (skill {@code updated_by_name}), and
 * W5 (documents search & changed-files-first ranking).
 */
class WPhoneEngineeringApiTest {

  @TempDir Path tempDir;

  @Test
  void runnerMarkDrainingTransitionsAndEmitsRunnerChanged() {
    var clock = InstantSource.fixed(Instant.parse("2026-12-26T00:00:00Z"));
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      record Recorded(StreamLog.Event event, StreamLog.Audience audience) {}
      var events = new ArrayList<Recorded>();
      var log = new StreamLog(db, (event, audience) -> events.add(new Recorded(event, audience)));
      var runners = new RunnerStore(db, log, clock);
      var enrolled = runners.enroll("cloud-drain-1", RunnerStore.Kind.CLOUD_INCUS, null, 8, "ada");
      var id = enrolled.value().runner().id();
      runners.markOnline(id, "linux", "x86_64", "{}", 1);
      events.clear();

      var drained = runners.markDraining(id).orElseThrow();
      assertEquals(RunnerStore.Status.DRAINING, drained.status());
      assertEquals(1, events.size());
      assertEquals(StreamLog.EventType.RUNNER_CHANGED, events.getFirst().event().type());
      assertEquals(StreamLog.Audience.company(), events.getFirst().audience());
      var payloadObj =
          (Map<?, ?>) YamlUtil.parseMap(events.getFirst().event().payload()).get("object");
      assertEquals("draining", payloadObj.get("status"));

      // Idempotent second call returns empty.
      assertTrue(runners.markDraining(id).isEmpty());
      assertTrue(runners.markDraining("").isEmpty());
      // Disconnecting a draining runner does NOT overwrite draining -> offline.
      assertTrue(runners.markOffline(id).isEmpty());
      assertEquals(RunnerStore.Status.DRAINING, runners.findById(id).orElseThrow().status());
      // Reconnecting preserves draining status.
      var reconnected = runners.markOnline(id, "linux", "x86_64", "{}", 1).orElseThrow();
      assertEquals(RunnerStore.Status.DRAINING, reconnected.status());

      // Revoked runner cannot transition to draining.
      assertTrue(runners.revoke(id).isPresent());
      assertTrue(runners.markDraining(id).isEmpty());

      // Personal Mac draining emits personOnly audience.
      var owner = new FdeStore(db).add("owner1", "Owner One", "owner1@example.com", "member");
      var macEnrolled =
          runners.enroll("mac-drain-1", RunnerStore.Kind.PERSONAL_MAC, owner.id(), 4, "ada");
      var macId = macEnrolled.value().runner().id();
      events.clear();
      var macDrained = runners.markDraining(macId).orElseThrow();
      assertEquals(RunnerStore.Status.DRAINING, macDrained.status());
      assertEquals(1, events.size());
      assertEquals(StreamLog.EventType.RUNNER_CHANGED, events.getFirst().event().type());
      assertEquals(StreamLog.Audience.personOnly(owner.id()), events.getFirst().audience());
    }
  }

  @Test
  void skillUpdatedByNameResolvesByIdAndHandleWithoutTableScans() {
    var clock = InstantSource.fixed(Instant.parse("2026-12-26T00:00:00Z"));
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var stores = MessagingRouter.Stores.open(db, new StreamHub(StreamHub.Limits.DEFAULT), clock);
      var ada = stores.fdes().add("ada", "Ada Lovelace", "ada@example.com", "admin");
      var bob = stores.fdes().add("bob", "   ", "bob@example.com", "member");
      var skills = new SkillRegistryStore(db, clock);

      // Company skill stores handle ("ada") -> resolves to display name "Ada Lovelace".
      var co =
          skills.create(
              "ada", new CapabilityTypes.CreateSkill("release", "Release", "desc", "body", true));
      assertEquals("Ada Lovelace", co.updatedByName());

      // Personal skill stores fde id (bob.id()) with blank display_name -> falls back to handle
      // "bob".
      var personal =
          skills
              .createPersonalPositioned(
                  bob.id(),
                  new CapabilityTypes.CreateSkill("notes", "Notes", "desc", "body", false))
              .value();
      assertEquals("bob", personal.updatedByName());

      // Unknown / system actor -> null (omitted on wire).
      var sys =
          skills.create(
              "system-bot",
              new CapabilityTypes.CreateSkill("sys-skill", "Sys", "desc", "body", false));
      assertNull(sys.updatedByName());

      // Channel skill join preserves column alignment & updated_by_name.
      var ch = stores.channels().createChannel(ada.id(), "c-sk", "skills").value().id();
      skills.attachToChannel(ada.id(), ch, co.id());
      var attached = skills.channelSkillsPositioned(ada.id(), ch).value();
      assertEquals(1, attached.size());
      assertEquals("Ada Lovelace", attached.getFirst().skill().updatedByName());
      assertEquals(ada.id(), attached.getFirst().attachedBy());

      // Verify zero SCAN on fdes in EXPLAIN QUERY PLAN.
      var plan =
          db.query(
              """
              EXPLAIN QUERY PLAN
              SELECT s.id,
                COALESCE(
                  (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
                     FROM fdes f WHERE f.id = s.updated_by),
                  (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
                     FROM fdes f WHERE f.handle = s.updated_by))
              FROM skills s WHERE s.scope = 'company'""",
              r -> r.text(3));
      assertFalse(
          plan.stream().anyMatch(line -> line.contains("SCAN f")),
          "Expected indexed lookup on fdes, got: " + plan);
    }
  }

  @Test
  void documentsSearchRanksChangedFilesFirstAndValidatesQueryAndLimit() throws Exception {
    // Pure porcelain-z parser covers modified, untracked, renamed, copied, spaces, unicode,
    // malformed entries, truncated renames, and skips all worktree-deleted statuses.
    var rawPorcelain =
        " M src/App.swift\0"
            + "?? docs/new file.md\0"
            + "?? docs/café.md\0"
            + "R  src/New.swift\0src/Old.swift\0"
            + "C  src/Copy.swift\0src/Orig.swift\0"
            + " D gone1.txt\0"
            + "D  gone2.txt\0"
            + "DD gone3.txt\0"
            + "MD gone4.txt\0"
            + "AD gone5.txt\0"
            + "RD gone6.txt\0old6.txt\0"
            + "bad\0"
            + "MMXno-space.txt\0"
            + "R  src/Truncated.swift";
    var status = GitPorcelainParser.parseStatus(rawPorcelain.getBytes(StandardCharsets.UTF_8));
    assertEquals(
        Set.of(
            "src/App.swift",
            "docs/new file.md",
            "docs/café.md",
            "src/New.swift",
            "src/Copy.swift",
            "src/Truncated.swift"),
        status.changedPaths());
    assertEquals(12, status.totalEntries());
    assertEquals(Set.of(), GitPorcelainParser.parseChangedPaths(null));
    assertEquals(Set.of(), GitPorcelainParser.parseChangedPaths(new byte[0]));

    // IncusDocumentBackend uses core.fsmonitor=false + core.pager=cat, streams bounded raw bytes,
    // and degrades cleanly on non-git or >1 MiB truncated output.
    var okShell = new ScriptedShellExecutor();
    okShell.onOk("find", "src/App.swift\t10\t1700000000.0\nnotes.md\t20\t1700000000.0\n");
    okShell.on(
        "--porcelain=v1",
        new ScriptedShellExecutor.Result(0, " M src/App.swift\0?? notes.md\0 D gone.txt\0", ""));
    var incusBackend = new IncusDocumentBackend(okShell);
    var incusListing = incusBackend.listWorkspaceWithChanges("acme-ws", 6, 100);
    assertEquals(Set.of("src/App.swift", "notes.md"), incusListing.changedPaths());
    assertEquals(Optional.of(3), incusListing.changedCount());
    assertTrue(
        okShell.invocations().stream()
            .anyMatch(
                cmd -> cmd.contains("core.fsmonitor=false") && cmd.contains("core.pager=cat")));
    assertEquals(Set.of("src/App.swift", "notes.md"), incusBackend.changedFiles("acme-ws"));

    var errShell = new ScriptedShellExecutor();
    errShell.on("--porcelain=v1", new ScriptedShellExecutor.Result(128, "", "not a git repo"));
    assertEquals(Set.of(), new IncusDocumentBackend(errShell).changedFiles("acme-ws"));

    var hugeShell = new ScriptedShellExecutor();
    hugeShell.onOk("--porcelain=v1", "?? " + "a".repeat(1024 * 1024 + 64) + "\0");
    assertEquals(Set.of(), new IncusDocumentBackend(hugeShell).changedFiles("acme-ws"));

    // Direct unit coverage for DocumentSearch tie-breaking, path-only match, and null changedPaths.
    var t = Instant.parse("2026-12-26T00:00:00Z");
    var tieFiles =
        List.of(
            new DocumentBackend.WorkspaceFile("src/app/Helper.swift", 10, t),
            new DocumentBackend.WorkspaceFile("src/app/MidApp.swift", 10, t),
            new DocumentBackend.WorkspaceFile("AppB.swift", 10, t),
            new DocumentBackend.WorkspaceFile("AppA.swift", 10, t));
    var tieResult =
        DocumentSearch.filterAndRank(
            new DocumentBackend.WorkspaceListing(tieFiles, null), List.of("app"), 10, 100);
    assertEquals(
        List.of("AppA.swift", "AppB.swift", "src/app/MidApp.swift", "src/app/Helper.swift"),
        tieResult.entries().stream().map(e -> e.file().relativePath()).toList());
    assertFalse(tieResult.truncated());
    assertTrue(
        DocumentSearch.filterAndRank(
                new DocumentBackend.WorkspaceListing(tieFiles, Set.of()), List.of("AppA"), 10, 3)
            .truncated());

    // Live HTTP endpoint tests for GET /v1/threads/{t}/documents?q=&limit=.
    var files =
        new ArrayList<DocumentBackend.WorkspaceFile>(
            List.of(
                new DocumentBackend.WorkspaceFile("docs/app-guide.md", 100, t),
                new DocumentBackend.WorkspaceFile("src/nested/app.swift", 120, t),
                new DocumentBackend.WorkspaceFile("src/App.swift", 200, t),
                new DocumentBackend.WorkspaceFile("src/OtherApp.swift", 150, t),
                new DocumentBackend.WorkspaceFile("README.md", 50, t)));
    var changed = Set.of("src/nested/app.swift");
    var changedCountCalls = new AtomicInteger();
    var backend =
        new DocumentBackend() {
          @Override
          public List<ListeningPort> listListeningPorts(String containerName) {
            return List.of();
          }

          @Override
          public List<WorkspaceFile> listWorkspaceFiles(
              String containerName, int maxDepth, int maxFiles) {
            return files.size() > maxFiles ? List.copyOf(files.subList(0, maxFiles)) : files;
          }

          @Override
          public WorkspaceListing listWorkspaceWithChanges(
              String containerName, int maxDepth, int maxFiles) {
            return new WorkspaceListing(
                listWorkspaceFiles(containerName, maxDepth, maxFiles), changed, Optional.of(1));
          }

          @Override
          public Optional<Integer> changedFileCount(String containerName) {
            changedCountCalls.incrementAndGet();
            return Optional.of(99);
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
          public Optional<String> gitHead(String containerName) {
            return Optional.empty();
          }
        };

    try (var bench =
        new PortalsDocsBench(
            tempDir,
            backend,
            (c, p) -> {
              throw new IOException("unused");
            },
            new ScriptedShellExecutor(),
            null,
            1024,
            1024)) {
      bench.setComputer("acme", "ws1", "running");
      var base = "/v1/threads/" + bench.threadId + "/documents";

      // Default list puts changed file first, flags changed=true/false, and updates cached
      // changed_files from the single listing without invoking changedFileCount separately.
      var listRes = bench.send("GET", base, bench.ownerToken, null, null);
      assertEquals(200, listRes.statusCode());
      assertEquals(0, changedCountCalls.get());
      var listBody = YamlUtil.parseMap(listRes.body());
      assertFalse(listBody.containsKey("truncated"));
      @SuppressWarnings("unchecked")
      var listDocs = (List<Map<String, Object>>) listBody.get("documents");
      assertEquals("src/nested/app.swift", listDocs.getFirst().get("path"));
      assertEquals(Boolean.TRUE, listDocs.getFirst().get("changed"));
      assertEquals(Boolean.FALSE, listDocs.get(1).get("changed"));
      var compRes =
          bench.send(
              "GET", "/v1/threads/" + bench.threadId + "/computer", bench.ownerToken, null, null);
      assertEquals(1, ((Number) YamlUtil.parseMap(compRes.body()).get("changed_files")).intValue());

      // Search ?q=app&limit=2 ranks changed first, then basename prefix, and sets truncated=true.
      var searchRes = bench.send("GET", base + "?q=app&limit=2", bench.ownerToken, null, null);
      assertEquals(200, searchRes.statusCode());
      var searchBody = YamlUtil.parseMap(searchRes.body());
      assertEquals(Boolean.TRUE, searchBody.get("truncated"));
      @SuppressWarnings("unchecked")
      var searchDocs = (List<Map<String, Object>>) searchBody.get("documents");
      assertEquals(
          List.of("src/nested/app.swift", "src/App.swift"),
          searchDocs.stream().map(d -> d.get("path")).toList());

      // Multi-word AND search matches across path segments.
      var multiRes = bench.send("GET", base + "?q=src%20other", bench.ownerToken, null, null);
      assertEquals(200, multiRes.statusCode());
      @SuppressWarnings("unchecked")
      var multiDocs =
          (List<Map<String, Object>>) YamlUtil.parseMap(multiRes.body()).get("documents");
      assertEquals(
          List.of("src/OtherApp.swift"), multiDocs.stream().map(d -> d.get("path")).toList());

      // Blank query behaves like unfiltered list.
      assertEquals(
          200, bench.send("GET", base + "?q=%20%20", bench.ownerToken, null, null).statusCode());

      // Invalid q / limit (including leading '+', negative, overflow) / unknown params -> 422.
      assertEquals(
          422,
          bench
              .send("GET", base + "?q=" + "a".repeat(201), bench.ownerToken, null, null)
              .statusCode());
      assertEquals(
          422,
          bench.send("GET", base + "?q=bad%00char", bench.ownerToken, null, null).statusCode());
      assertEquals(
          422, bench.send("GET", base + "?limit=0", bench.ownerToken, null, null).statusCode());
      assertEquals(
          422, bench.send("GET", base + "?limit=501", bench.ownerToken, null, null).statusCode());
      assertEquals(
          422, bench.send("GET", base + "?limit=%2B10", bench.ownerToken, null, null).statusCode());
      assertEquals(
          422, bench.send("GET", base + "?limit=-1", bench.ownerToken, null, null).statusCode());
      assertEquals(
          422, bench.send("GET", base + "?limit=99999", bench.ownerToken, null, null).statusCode());
      assertEquals(
          422, bench.send("GET", base + "?limit=abc", bench.ownerToken, null, null).statusCode());
      assertEquals(
          422, bench.send("GET", base + "?unknown=1", bench.ownerToken, null, null).statusCode());

      // Large workspace (>500 files): search still finds matches past 500, and exceeding
      // MAX_SCAN_FILES (4000) reports truncated=true even when only 1 file matches ?q=.
      for (var i = 0; i < DocumentDiffService.MAX_SCAN_FILES; i++) {
        files.add(new DocumentBackend.WorkspaceFile("pkg/file-" + i + ".txt", 10, t));
      }
      var needleRes = bench.send("GET", base + "?q=file-3500", bench.ownerToken, null, null);
      assertEquals(200, needleRes.statusCode());
      var needleBody = YamlUtil.parseMap(needleRes.body());
      assertEquals(Boolean.TRUE, needleBody.get("truncated"));
      @SuppressWarnings("unchecked")
      var needleDocs = (List<Map<String, Object>>) needleBody.get("documents");
      assertEquals(
          List.of("pkg/file-3500.txt"), needleDocs.stream().map(d -> d.get("path")).toList());
    }
  }
}
