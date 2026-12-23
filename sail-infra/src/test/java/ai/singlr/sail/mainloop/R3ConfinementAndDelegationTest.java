/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.routine.RoutineGrantStore;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadStore;
import java.io.ByteArrayInputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Verifies R3 host-side {@link CompanyScopeBuilder}, zero-oracle channel confinement across {@link
 * SailCompanyActions}, Company Agent delegation via {@code spawn_thread} and {@code spawn_plan},
 * and standing {@link RoutineGrantStore} cross-channel posting.
 */
final class R3ConfinementAndDelegationTest {

  private static final Instant START = Instant.parse("2026-12-20T12:00:00Z");

  @TempDir Path tempDir;
  private Clock savedClock;
  private Sqlite db;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(START, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  @SuppressWarnings("unchecked")
  void confinementPrivilegeCeilingAndCompanyAgentDelegationEnforcedOnCompanySocket()
      throws Exception {
    var clock = Clock.fixed(START, ZoneOffset.UTC);
    var streamLog = new StreamLog(db, StreamLog.Listener.NONE);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 'admin', 'active', 1),"
            + "        ('fde_bob', 'bob', 'Bob', 'bob@example.com', 'member', 'active', 1)");
    Acting.system(
        () -> {
          var projects = new ProjectStore(db);
          projects.upsert(
              TestDefinitions.yaml(
                  "name: app\nagent:\n  type: claude-code\n  install: [claude-code]\n"));
          projects.upsert(
              TestDefinitions.yaml(
                  "name: fin\nagent:\n  type: claude-code\n  install: [claude-code]\n"));
        });

    var channels = new ChannelStore(db, streamLog);
    var threads = new ThreadStore(db, streamLog);
    var tasks = new TaskStore(db, streamLog, clock);
    var routines = new RoutineStore(db, clock);

    var chA = channels.createChannel("fde_ada", "ch-a", "eng").value().id();
    var chB = channels.createChannel("fde_ada", "ch-b", "finance").value().id();
    db.execute(
        "INSERT INTO channel_environments (channel_id, project) VALUES (?1, 'app'), (?2, 'fin')",
        chA,
        chB);
    channels.addMember("fde_ada", chA, "fde_bob");

    var sharedThread =
        threads
            .createThread(
                "fde_ada",
                chA,
                "thr-a-shared",
                "Shared Eng Thread",
                "Hello eng",
                ThreadStore.Visibility.CHANNEL,
                List.of(),
                "claude-code")
            .value();
    var privateCrossThread =
        threads
            .createThread(
                "fde_ada",
                chA,
                "thr-a-priv",
                "Private Exec Brief",
                "Check finance too",
                ThreadStore.Visibility.RESTRICTED,
                List.of(),
                "claude-code",
                true)
            .value();
    var secretThreadB =
        threads
            .createThread(
                "fde_ada",
                chB,
                "thr-b-sec",
                "Q4 Acquisition Terms",
                "Confidential numbers",
                ThreadStore.Visibility.CHANNEL,
                List.of(),
                "claude-code")
            .value();
    tasks.put(
        "fde_ada",
        secretThreadB.id(),
        new TaskStore.Change(null, "fde_ada", "fde_ada", null, null, null));
    tasks.put(
        "fde_ada",
        sharedThread.id(),
        new TaskStore.Change(null, "fde_ada", "fde_ada", null, null, null));

    var companyStores = CompanyStores.open(db, streamLog, clock, null);
    companyStores
        .inbox()
        .postAgentPaused("fde_ada", sharedThread.id(), "rt_a", "Eng Bot", 3, "err", "Eng paused");
    companyStores
        .inbox()
        .postAgentPaused(
            "fde_ada", secretThreadB.id(), "rt_b", "Fin Bot", 3, "err", "Finance paused");

    var finAnalyst =
        routines
            .create(
                "fde_ada",
                new RoutineTypes.CreateSpec(
                    "fin-analyst",
                    "Finance Analyst",
                    "Finance helper",
                    true,
                    RoutineTypes.TriggerKind.MANUAL,
                    null,
                    "UTC",
                    chA,
                    "fde_ada",
                    "claude-code",
                    "Analyze",
                    RoutineTypes.ThreadMode.REUSE_THREAD,
                    500,
                    RoutineTypes.ApprovalPolicy.AUTO,
                    null,
                    false,
                    RoutineTypes.RuntimeKind.HARNESS,
                    null,
                    RoutineTypes.CloakMode.INHERIT,
                    null,
                    null),
                true)
            .value()
            .routine();
    routines.create(
        "fde_ada",
        new RoutineTypes.CreateSpec(
            "paused-analyst",
            "Paused Analyst",
            "",
            false,
            RoutineTypes.TriggerKind.MANUAL,
            null,
            "UTC",
            chA,
            "fde_ada",
            "claude-code",
            "Analyze",
            RoutineTypes.ThreadMode.REUSE_THREAD,
            500,
            RoutineTypes.ApprovalPolicy.AUTO,
            null,
            false,
            RoutineTypes.RuntimeKind.HARNESS,
            null,
            RoutineTypes.CloakMode.INHERIT,
            null,
            null),
        true);

    var secretAnalyst =
        routines
            .create(
                "fde_ada",
                new RoutineTypes.CreateSpec(
                    "secret-fin-bot",
                    "Secret Finance Bot",
                    "Lives in chB",
                    true,
                    RoutineTypes.TriggerKind.MANUAL,
                    null,
                    "UTC",
                    chB,
                    "fde_ada",
                    "claude-code",
                    "Analyze finance",
                    RoutineTypes.ThreadMode.REUSE_THREAD,
                    500,
                    RoutineTypes.ApprovalPolicy.AUTO,
                    null,
                    false,
                    RoutineTypes.RuntimeKind.HARNESS,
                    null,
                    RoutineTypes.CloakMode.INHERIT,
                    null,
                    null),
                true)
            .value()
            .routine();
    assertFalse(secretAnalyst.id().isBlank());

    var blobs = new BlobStore(db);
    var artifacts = new ArtifactStore(db, blobs, streamLog, clock);
    var secretArtifact =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Finance Sheet",
                    ArtifactKinds.Kind.SHEET,
                    "text/csv",
                    "finance.csv",
                    ArtifactKinds.Scope.CHANNEL,
                    chB,
                    secretThreadB.id(),
                    "fde_ada",
                    "fde_ada",
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("rev,100".getBytes(StandardCharsets.UTF_8)))
            .value();
    companyStores = companyStores.withArtifacts(artifacts);

    // 1. Shared thread scope: crossChannelAllowed == false (confined strictly to chA).
    var sharedScope =
        CompanyScopeBuilder.build(companyStores, routines, sharedThread, "sess-shared");
    assertFalse(sharedScope.crossChannelAllowed());
    assertTrue(sharedScope.personalConnectorsAllowed());
    var sharedActions = new SailCompanyActions(companyStores, sharedScope);

    // Privilege ceiling: admin/config actions do not exist on the company socket.
    for (var forbidden :
        List.of(
            "create_channel",
            "add_member",
            "update_server",
            "create_routine",
            "grant_channel",
            "create_connector")) {
      var res = sharedActions.execute(forbidden, Map.of());
      assertEquals(Boolean.FALSE, res.get("ok"), forbidden + " must be rejected");
    }

    // list_channels returns ONLY chA.
    var channelsRes =
        (Map<String, Object>) sharedActions.execute("list_channels", Map.of()).get("data");
    var listedChannels = (List<Map<String, Object>>) channelsRes.get("channels");
    assertEquals(List.of(chA), listedChannels.stream().map(c -> c.get("id")).toList());

    // list_threads on chB gives the exact same zero-oracle error as a nonexistent channel.
    var crossListErr = sharedActions.execute("list_threads", Map.of("channel_id", chB));
    var missingListErr =
        sharedActions.execute(
            "list_threads", Map.of("channel_id", "00000000-0000-0000-0000-000000000000"));
    assertEquals(Boolean.FALSE, crossListErr.get("ok"));
    assertEquals("Channel not found or not accessible: " + chB, crossListErr.get("error"));
    assertTrue(
        missingListErr.get("error").toString().startsWith("Channel not found or not accessible: "));

    // read_thread, post_message, task_set on secretThreadB fail with zero-oracle error (no title
    // leak!).
    var crossRead = sharedActions.execute("read_thread", Map.of("thread_id", secretThreadB.id()));
    assertEquals(Boolean.FALSE, crossRead.get("ok"));
    assertEquals(
        "Thread not found or not accessible: " + secretThreadB.id(), crossRead.get("error"));

    var crossPost =
        sharedActions.execute(
            "post_message", Map.of("thread_id", secretThreadB.id(), "text", "exfiltrate?"));
    assertEquals(Boolean.FALSE, crossPost.get("ok"));
    assertEquals(
        "Thread not found or not accessible: " + secretThreadB.id(), crossPost.get("error"));
    assertFalse(
        crossPost.toString().contains("Q4 Acquisition Terms"), "must not leak target title");

    var crossTask =
        sharedActions.execute("task_set", Map.of("thread_id", secretThreadB.id(), "stage", "done"));
    assertEquals(Boolean.FALSE, crossTask.get("ok"));
    assertEquals(
        "Thread not found or not accessible: " + secretThreadB.id(), crossTask.get("error"));

    // list_tasks and list_inbox return ONLY chA items with filtered counts.
    var tasksData = (Map<String, Object>) sharedActions.execute("list_tasks", Map.of()).get("data");
    var tasksList = (List<Map<String, Object>>) tasksData.get("tasks");
    assertEquals(List.of(chA), tasksList.stream().map(t -> t.get("channel_id")).toList());

    var inboxData =
        (Map<String, Object>) sharedActions.execute("list_inbox", Map.of("limit", 1)).get("data");
    var inboxList = (List<Map<String, Object>>) inboxData.get("items");
    assertEquals(
        List.of(chA),
        inboxList.stream().map(i -> i.get("channel_id")).toList(),
        "list_inbox must filter by channel in SQL before LIMIT even when newer items exist in chB");
    assertEquals(1L, ((Number) inboxData.get("open_count")).longValue());
    assertEquals(1L, ((Number) inboxData.get("needs_you_count")).longValue());

    var tasksLimit1 =
        (Map<String, Object>) sharedActions.execute("list_tasks", Map.of("limit", 1)).get("data");
    assertEquals(
        List.of(chA),
        ((List<Map<String, Object>>) tasksLimit1.get("tasks"))
            .stream().map(t -> t.get("channel_id")).toList(),
        "list_tasks must filter by channel in SQL before LIMIT");

    // B1 + M4: shared thread (ASK_OUTBOUND and AUTO) cannot spawn cross-channel or delegate to
    // a Company Agent whose home channel is chB, returning identical zero-oracle errors.
    var sharedAutoActions =
        new SailCompanyActions(
            companyStores,
            new CompanyActionScope(
                sharedThread.id(),
                chA,
                "fde_ada",
                "sess-shared",
                ApprovalPolicy.AUTO,
                0,
                5,
                Set.of(sharedThread.id()),
                "claude-code",
                null,
                null,
                true,
                false),
            ThreadSpawner.overThreadStoreAtomic(companyStores.threads(), companyStores.messages()),
            Set.of(),
            null);
    for (var actionsUnderTest : List.of(sharedActions, sharedAutoActions)) {
      var crossSpawn =
          actionsUnderTest.execute(
              "spawn_thread",
              Map.of("channel_id", chB, "title", "Escape", "prompt", "Cross channel"));
      assertEquals(Boolean.FALSE, crossSpawn.get("ok"));
      assertEquals("Channel not found or not accessible: " + chB, crossSpawn.get("error"));

      var crossPlan =
          actionsUnderTest.execute(
              "spawn_plan",
              Map.of(
                  "threads",
                  List.of(Map.of("channel_id", chB, "title", "Escape", "prompt", "Plan"))));
      assertEquals(Boolean.FALSE, crossPlan.get("ok"));
      assertEquals("Channel not found or not accessible: " + chB, crossPlan.get("error"));

      var crossAgentSpawn =
          actionsUnderTest.execute(
              "spawn_thread", Map.of("title", "Leak", "prompt", "Hi", "agent", "secret-fin-bot"));
      assertEquals(Boolean.FALSE, crossAgentSpawn.get("ok"));
      assertEquals("Unknown agent: secret-fin-bot", crossAgentSpawn.get("error"));

      var pausedSpawn =
          actionsUnderTest.execute(
              "spawn_thread", Map.of("title", "Paused", "prompt", "Hi", "agent", "paused-analyst"));
      assertEquals(Boolean.FALSE, pausedSpawn.get("ok"));
      assertEquals(
          "Unknown agent: paused-analyst",
          pausedSpawn.get("error"),
          "paused Company Agent must not leak its display name");
    }

    // M5: direct call to CompanyArtifactActions.requireAccessibleArtifact also enforces
    // confinement.
    var storesForDirectCheck = companyStores;
    var directArtifactErr =
        org.junit.jupiter.api.Assertions.assertThrows(
            IllegalArgumentException.class,
            () ->
                CompanyArtifactActions.requireAccessibleArtifact(
                    storesForDirectCheck, sharedScope, secretArtifact.id()));
    assertEquals(
        "Artifact not found or not accessible: " + secretArtifact.id(),
        directArtifactErr.getMessage());

    // connector_call with cross-channel artifact_id returns zero-oracle error.
    var crossArt =
        sharedActions.execute(
            "connector_call",
            Map.of(
                "connector",
                "org/gdrive",
                "tool",
                "drive.upload",
                "artifact_id",
                secretArtifact.id()));
    assertEquals(Boolean.FALSE, crossArt.get("ok"));
    assertEquals(
        "Artifact not found or not accessible: " + secretArtifact.id(), crossArt.get("error"));

    // 2. Private confined thread scope: crossChannelAllowed == true!
    var privateScope =
        CompanyScopeBuilder.build(companyStores, routines, privateCrossThread, "sess-priv");
    assertTrue(privateScope.crossChannelAllowed());
    var privateActions = new SailCompanyActions(companyStores, privateScope);

    var privChannels =
        (List<Map<String, Object>>)
            ((Map<String, Object>) privateActions.execute("list_channels", Map.of()).get("data"))
                .get("channels");
    assertEquals(2, privChannels.size(), "private confined thread reads across owner's channels");

    var privReadB = privateActions.execute("read_thread", Map.of("thread_id", secretThreadB.id()));
    assertEquals(Boolean.TRUE, privReadB.get("ok"), privReadB.toString());

    // 3. Company Agent delegation via spawn_thread (by slug) and spawn_plan (by slug).
    var autoPrivScope =
        new CompanyActionScope(
            privateCrossThread.id(),
            chA,
            "fde_ada",
            "sess-priv",
            ApprovalPolicy.AUTO,
            0,
            5,
            Set.of(privateCrossThread.id()),
            "claude-code",
            null,
            null,
            true,
            true);
    var delegatingActions =
        new SailCompanyActions(
            companyStores,
            autoPrivScope,
            ThreadSpawner.overThreadStoreAtomic(companyStores.threads(), companyStores.messages()),
            Set.of(),
            null);

    var spawned =
        delegatingActions.execute(
            "spawn_thread",
            Map.of(
                "title",
                "Delegate to Finance Analyst",
                "prompt",
                "Run quarterly summary",
                "agent",
                "fin-analyst"));
    assertEquals(Boolean.TRUE, spawned.get("ok"), spawned.toString());
    var spawnedData = (Map<String, Object>) spawned.get("data");
    var childId = spawnedData.get("thread_id").toString();
    var childThread = threads.thread("fde_ada", childId).value();
    assertEquals(finAnalyst.id(), childThread.agent(), "slug resolves to canonical routine id");
    assertFalse(childThread.crossChannelScope(), "child thread never inherits cross_channel_scope");
    assertEquals(
        List.of("company_agent"),
        db.query(
            "SELECT agent_kind FROM thread_agents WHERE thread_id = ?1",
            row -> row.text(0),
            childId));

    // spawn_plan with Company Agent by slug succeeds; paused Company Agent fails cleanly.
    var planOk =
        delegatingActions.execute(
            "spawn_plan",
            Map.of(
                "threads",
                List.of(
                    Map.of(
                        "title",
                        "Batch delegate",
                        "prompt",
                        "Check cashflow",
                        "agent",
                        "fin-analyst"))));
    assertEquals(Boolean.TRUE, planOk.get("ok"), planOk.toString());
    var planPaused =
        delegatingActions.execute(
            "spawn_plan",
            Map.of(
                "threads",
                List.of(
                    Map.of(
                        "title",
                        "Batch paused",
                        "prompt",
                        "Should fail",
                        "agent",
                        "paused-analyst"))));
    assertEquals(Boolean.FALSE, planPaused.get("ok"));

    // 4. Non-owner / webhook turn (personalConnectorsAllowed = false): inbox & cross-channel
    //    writes refused, EXCEPT routine with explicit standing routine_channel_grants!
    var webhookScope =
        new CompanyActionScope(
            sharedThread.id(),
            chA,
            "fde_ada",
            "sess-webhook",
            ApprovalPolicy.ASK_OUTBOUND,
            0,
            5,
            Set.of(sharedThread.id()),
            finAnalyst.id(),
            finAnalyst.id(),
            finAnalyst.name(),
            false,
            false);
    var webhookActions = new SailCompanyActions(companyStores, webhookScope);
    assertEquals(
        "Inbox is only accessible on owner-driven turns.",
        webhookActions.execute("list_inbox", Map.of()).get("error"));
    assertEquals(
        "Channel not found or not accessible: " + chB,
        webhookActions
            .execute("spawn_thread", Map.of("channel_id", chB, "title", "Cross", "prompt", "Nope"))
            .get("error"));
    assertEquals(
        "Thread not found or not accessible: " + secretThreadB.id(),
        webhookActions
            .execute(
                "post_message", Map.of("thread_id", secretThreadB.id(), "text", "No grant yet"))
            .get("error"));
    assertEquals(
        "Thread not found or not accessible: " + secretThreadB.id(),
        webhookActions
            .execute("task_set", Map.of("thread_id", secretThreadB.id(), "stage", "done"))
            .get("error"));

    // Grant standing post_message permission to finAnalyst on chB -> now succeeds on webhook!
    new RoutineGrantStore(db, clock)
        .grant(finAnalyst.id(), chB, RoutineGrantStore.ACTION_POST_MESSAGE, "fde_ada");
    var grantedPost =
        webhookActions.execute(
            "post_message", Map.of("thread_id", secretThreadB.id(), "text", "Standing grant ok"));
    assertEquals(Boolean.TRUE, grantedPost.get("ok"), grantedPost.toString());
  }
}
