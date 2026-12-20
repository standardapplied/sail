/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.traces.ColdTraceStore;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Unit tests for K2 core auth status, person auth inspection, steps/runs/traces billing. */
class AgentAuthStoreTest {

  private static final Instant T0 = Instant.parse("2026-12-19T10:00:00Z");

  @TempDir Path tempDir;

  private Sqlite db;
  private FdeStore fdes;
  private StreamLog streamLog;
  private List<StreamLog.Event> events;
  private String adaId;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    events = new ArrayList<>();
    streamLog = new StreamLog(db, (event, audience) -> events.add(event));
    db.streamListener((event, audience) -> events.add(event));
    fdes = new FdeStore(db);
    adaId = fdes.add("ada", "Ada", "ada@example.com", "admin").id();
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void personAuthStoreChecksPrimaryCredentialPathAndRejectsSymlinks() throws Exception {
    var store = PersonAuthStore.beside(db.path());
    var claude = Harnesses.of("claude-code");
    var codex = Harnesses.of("codex");
    var agy = Harnesses.of("antigravity");

    assertFalse(store.hasCredentials(adaId, claude));
    assertFalse(PersonAuthStore.EMPTY.hasCredentials(adaId, claude));
    assertEquals(PersonAuthStore.EMPTY, PersonAuthStore.beside(null));

    // Non-credential preference file .claude.json alone does not count as signed in.
    var personDir = store.personDir(adaId);
    Files.writeString(personDir.resolve(".claude.json"), "{\"numStartups\":1}\n");
    assertFalse(store.hasCredentials(adaId, claude));

    // Empty credentials file does not count either.
    var credFile = personDir.resolve(".claude").resolve(".credentials.json");
    Files.createDirectories(credFile.getParent());
    Files.writeString(credFile, "");
    assertFalse(store.hasCredentials(adaId, claude));

    // Non-empty .claude/.credentials.json counts as signed in.
    Files.writeString(credFile, "{\"token\":\"ok\"}\n");
    assertTrue(store.hasCredentials(adaId, claude));
    assertTrue(store.credentialsModifiedAt(adaId, claude).isPresent());

    // Directory-valued Antigravity (.gemini) requires at least one non-empty regular file.
    var geminiDir = personDir.resolve(".gemini");
    Files.createDirectories(geminiDir);
    assertFalse(store.hasCredentials(adaId, agy));
    Files.writeString(geminiDir.resolve("oauth_creds.json"), "{\"access_token\":\"ok\"}\n");
    assertTrue(store.hasCredentials(adaId, agy));

    // Symlink in credential path is refused.
    var codexDir = personDir.resolve(".codex");
    Files.createDirectories(codexDir);
    var outside = tempDir.resolve("outside.json");
    Files.writeString(outside, "{}");
    Files.createSymbolicLink(codexDir.resolve("auth.json"), outside);
    assertThrows(IOException.class, () -> store.hasCredentials(adaId, codex));
  }

  @Test
  void agentAuthStorePrecedenceSignedOutAndCapture() throws Exception {
    var store = PersonAuthStore.beside(db.path());
    var logins = fdes.logins();

    // Initially signed out.
    var initial =
        AgentAuthStore.resolveAll(
            db, adaId, List.of("claude-code", "codex", "antigravity"), logins, store);
    assertEquals(AgentAuthStore.Status.signedOut(), initial.get("claude-code"));
    assertEquals(AgentAuthStore.Status.signedOut(), initial.get("codex"));

    // Unknown when personAuth is null or harness is unknown.
    assertEquals(
        AgentAuthStore.Status.unknown(),
        AgentAuthStore.resolve(db, adaId, "claude-code", logins, null));
    assertEquals(
        AgentAuthStore.Status.unknown(),
        AgentAuthStore.resolve(db, adaId, "no-such-harness", logins, store));

    // Write subscription credentials for claude-code.
    var credFile = store.personDir(adaId).resolve(".claude").resolve(".credentials.json");
    Files.createDirectories(credFile.getParent());
    Files.writeString(credFile, "{\"oauth\":true}\n");
    Files.setLastModifiedTime(credFile, FileTime.from(T0));

    assertEquals(
        AgentAuthStore.Status.signedIn(AgentAuthStore.AuthSource.SUBSCRIPTION),
        AgentAuthStore.resolve(db, adaId, "claude-code", logins, store));

    // Storing a default API key takes precedence over subscription.
    logins.store(adaId, Harnesses.of("claude-code"), "default", "api-key", "sk-ant-test");
    assertEquals(
        AgentAuthStore.Status.signedIn(AgentAuthStore.AuthSource.API_KEY),
        AgentAuthStore.resolve(db, adaId, "claude-code", logins, store));

    // Removing the API key falls back to subscription.
    logins.remove(adaId, Harnesses.of("claude-code"), "default");
    assertEquals(
        AgentAuthStore.Status.signedIn(AgentAuthStore.AuthSource.SUBSCRIPTION),
        AgentAuthStore.resolve(db, adaId, "claude-code", logins, store));

    // Turn detecting SignedOut marks signed_out_at >= mtime, flipping status to false + event.
    events.clear();
    db.transaction(
        () ->
            AgentAuthStore.recordSignedOutInTx(
                db, streamLog, adaId, "claude-code", T0.plusSeconds(5)));
    assertEquals(
        AgentAuthStore.Status.signedOut(),
        AgentAuthStore.resolve(db, adaId, "claude-code", logins, store));
    assertEquals(1, events.size());
    assertEquals(StreamLog.EventType.AGENT_AUTH_CHANGED, events.getFirst().type());
    assertEquals(adaId, events.getFirst().personId());

    // Stale credential file (mtime <= signed_out_at) must NOT clear signed_out_at or emit
    // signed_in.
    events.clear();
    assertEquals(
        Optional.empty(),
        AgentAuthStore.recordCaptured(
            db, streamLog, adaId, "claude-code", logins, store, T0.plusSeconds(8)));
    assertEquals(
        AgentAuthStore.Status.signedOut(),
        AgentAuthStore.resolve(db, adaId, "claude-code", logins, store));
    assertTrue(events.isEmpty(), "stale credentials must not emit agent_auth.changed");

    // Writing a fresher credential file (mtime > signed_out_at) clears signed_out_at and emits.
    Files.setLastModifiedTime(credFile, FileTime.from(T0.plusSeconds(9)));
    var captured =
        AgentAuthStore.recordCaptured(
            db, streamLog, adaId, "claude-code", logins, store, T0.plusSeconds(10));
    assertEquals(
        Optional.of(AgentAuthStore.Status.signedIn(AgentAuthStore.AuthSource.SUBSCRIPTION)),
        captured);
    assertEquals(
        AgentAuthStore.Status.signedIn(AgentAuthStore.AuthSource.SUBSCRIPTION),
        AgentAuthStore.resolve(db, adaId, "claude-code", logins, store));
    assertEquals(1, events.size());
    var payload = YamlUtil.parseMap(events.getFirst().payload());
    assertEquals("agent_auth.changed", payload.get("type"));

    // Capture returns empty when no credentials exist for that harness.
    assertEquals(
        Optional.empty(),
        AgentAuthStore.recordCaptured(
            db, streamLog, adaId, "codex", logins, store, T0.plusSeconds(11)));

    // ChannelComputers.owns recognizes a person's own standalone signin-<8hex> workspace in a
    // channel environment project, rejecting mismatched names, tags, or non-members.
    var channels = new ChannelStore(db, streamLog);
    var ch = channels.createChannel(adaId, "ch-si", "signin-ch").value();
    db.execute(
        "INSERT INTO projects (name, definition, created_at, updated_at)"
            + " VALUES ('env-a', '{}', ?1, ?1)",
        T0);
    db.execute(
        "INSERT INTO channel_environments (channel_id, project) VALUES (?1, 'env-a')", ch.id());
    var cc = new ChannelComputers(db);
    var signInWs = ChannelComputers.signInWorkspaceName(adaId);
    var signInTag = ChannelComputers.SIGN_IN_TAG_PREFIX + adaId;
    assertTrue(cc.owns("ada", "env-a", signInWs, null));
    assertTrue(cc.owns("ada", "env-a", signInWs, signInTag));
    assertFalse(cc.owns("ada", "env-a", signInWs, "signin:other"));
    assertFalse(cc.owns("ada", "env-a", "signin-deadbeef", null));
    assertFalse(cc.owns("ada", "env-other", signInWs, signInTag));
    assertFalse(cc.owns("nobody", "env-a", signInWs, signInTag));
  }

  @Test
  void stepsDetailAndRoutineRunBillingSourceRules() {
    assertNull(TurnItems.stepsDetail(null, new TurnStore.Usage(1L, 1L, 0.5, 1_000L)));
    var subDetail =
        YamlUtil.parseMap(
            TurnItems.stepsDetail("subscription", new TurnStore.Usage(1L, 1L, 0.5, 1_000L)));
    assertEquals("subscription", subDetail.get("billing_source"));
    assertFalse(subDetail.containsKey("cost_cents"), "subscription steps never expose cost_cents");

    var keyDetail =
        YamlUtil.parseMap(
            TurnItems.stepsDetail("api_key", new TurnStore.Usage(1L, 1L, 0.41, 1_000L)));
    assertEquals("api_key", keyDetail.get("billing_source"));
    assertEquals(41, keyDetail.get("cost_cents"));

    var channels = new ChannelStore(db, streamLog);
    var threads = new ThreadStore(db, streamLog);
    var ch = channels.createChannel(adaId, "ch-bill", "billing").value();
    var tSub =
        threads
            .createThread(
                adaId,
                ch.id(),
                "th-bill-sub",
                "Sub run",
                "go",
                ThreadStore.Visibility.CHANNEL,
                List.of(),
                "none")
            .value();
    var tKey =
        threads
            .createThread(
                adaId,
                ch.id(),
                "th-bill-key",
                "Key run",
                "go",
                ThreadStore.Visibility.CHANNEL,
                List.of(),
                "none")
            .value();

    var routines = new RoutineStore(db, () -> T0);
    var rSub =
        routines
            .create(
                adaId,
                new RoutineTypes.CreateSpec(
                    "sub-agent",
                    "Sub Agent",
                    "",
                    true,
                    RoutineTypes.TriggerKind.MANUAL,
                    null,
                    "UTC",
                    ch.id(),
                    adaId,
                    "claude-code",
                    "check",
                    RoutineTypes.ThreadMode.NEW_THREAD,
                    10L,
                    RoutineTypes.ApprovalPolicy.AUTO),
                true)
            .value()
            .routine();
    var claimedSub = routines.claimTriggered(rSub.id(), "manual", false, T0).orElseThrow();
    routines.attachThread(claimedSub.run().id(), rSub.id(), tSub.id(), false);
    routines.setRunBillingSource(claimedSub.run().id(), "subscription");
    assertEquals(
        Optional.empty(),
        routines.finishTurnForThread(tSub.id(), 500L, "subscription", true, T0.plusSeconds(5)),
        "subscription run does not trip dollar cap");
    var finishedSub = routines.findRunById(claimedSub.run().id()).orElseThrow();
    assertEquals("subscription", finishedSub.billingSource());
    assertEquals(0L, finishedSub.costCents());
    assertEquals(RoutineTypes.RunStatus.COMPLETED, finishedSub.status());

    var claimedKey =
        routines.claimTriggered(rSub.id(), "manual", false, T0.plusSeconds(10)).orElseThrow();
    routines.attachThread(claimedKey.run().id(), rSub.id(), tKey.id(), false);
    assertEquals(
        Optional.of(10L),
        routines.finishTurnForThread(tKey.id(), 25L, "api_key", true, T0.plusSeconds(15)));
    var finishedKey = routines.findRunById(claimedKey.run().id()).orElseThrow();
    assertEquals("api_key", finishedKey.billingSource());
    assertEquals(25L, finishedKey.costCents());
    assertEquals(RoutineTypes.RunStatus.BUDGET_EXCEEDED, finishedKey.status());
  }

  @Test
  void coldTraceStorePersistsBillingSourceAndUpgradesLegacyDb() throws Exception {
    var tracesDir = tempDir.resolve("traces");
    Files.createDirectories(tracesDir);
    // Create a legacy pre-K2 traces.db without the billing_source column.
    try (var legacy = Sqlite.open(tracesDir.resolve("traces.db"))) {
      legacy.execute(
          """
          CREATE TABLE traces (
              trace_id TEXT PRIMARY KEY,
              run_id TEXT NOT NULL,
              company_id TEXT NOT NULL,
              thread_id TEXT,
              agent_id TEXT NOT NULL,
              runtime_kind TEXT NOT NULL,
              model TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'running',
              tokens_in INTEGER NOT NULL DEFAULT 0,
              tokens_out INTEGER NOT NULL DEFAULT 0,
              cost_micro_usd INTEGER NOT NULL DEFAULT 0,
              human_approved INTEGER,
              human_steered INTEGER NOT NULL DEFAULT 0,
              zfs_reverted INTEGER NOT NULL DEFAULT 0,
              task_outcome TEXT,
              cloaked INTEGER NOT NULL DEFAULT 0,
              rl_eligible INTEGER NOT NULL DEFAULT 0,
              file_path TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              finished_at INTEGER
          )""");
    }
    try (var traces = new ColdTraceStore(tracesDir, () -> T0)) {
      var opened =
          traces.openRun(
              new ColdTraceStore.OpenRun(
                  "tr-1",
                  "run-1",
                  "co-1",
                  "th-1",
                  "claude-code",
                  "harness",
                  "claude-code",
                  false,
                  false,
                  false,
                  "subscription"));
      assertEquals("subscription", opened.billingSource());
      var reloaded = traces.find("tr-1").orElseThrow();
      assertEquals("subscription", reloaded.billingSource());
    }
  }
}
