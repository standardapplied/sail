/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes.CreateSkill;
import ai.singlr.sail.capability.CapabilityTypes.SkillScope;
import ai.singlr.sail.capability.CapabilityTypes.UpdateSkill;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.SkillAttachments;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.CreateConnector;
import ai.singlr.sail.connector.ConnectorTypes.UpdateConnector;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.CreateTriggerSpec;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.routine.RoutineTypes.TriggerRuleKind;
import ai.singlr.sail.routine.RoutineTypes.UpdateSpec;
import ai.singlr.sail.routine.RoutineTypes.UpdateTriggerSpec;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Direct {@code sail-core} store unit tests for {@link SkillAttachments}, {@link
 * PreconditionConflictException}, connector visibility/reauth/CAS, and routine/trigger idempotency
 * and CAS.
 */
class AgAhAiCoreStoresTest {

  private static final Instant T0 = Instant.parse("2026-12-28T10:00:00Z");
  private static final String CH_OPS = "00000000-0000-7000-8000-000000000001";
  private static final String CH_EXEC = "00000000-0000-7000-8000-000000000002";
  private static final String CH_ARCH = "00000000-0000-7000-8000-000000000003";

  @TempDir Path tempDir;

  private Sqlite db;
  private AtomicReference<Instant> clock;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    clock = new AtomicReference<>(T0);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada Lovelace', 'ada@test', 'admin', 'active', 1),"
            + " ('fde_bob', 'bob', 'Bob Builder', 'bob@test', 'member', 'active', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES (?1, 'ops', 'c-ops', 'fde_ada', 1),"
            + " (?2, 'exec', 'c-exec', 'fde_ada', 1),"
            + " (?3, 'arch', 'c-arch', 'fde_ada', 1)",
        CH_OPS,
        CH_EXEC,
        CH_ARCH);
    db.execute(
        "INSERT INTO channel_members (channel_id, member_id, kind, name, joined_at)"
            + " VALUES (?1, 'fde_ada', 'person', 'Ada Lovelace', 1),"
            + " (?1, 'fde_bob', 'person', 'Bob Builder', 1),"
            + " (?2, 'fde_ada', 'person', 'Ada Lovelace', 1),"
            + " (?3, 'fde_ada', 'person', 'Ada Lovelace', 1),"
            + " (?3, 'fde_bob', 'person', 'Bob Builder', 1)",
        CH_OPS,
        CH_EXEC,
        CH_ARCH);
    db.execute("UPDATE channels SET archived_at = 2 WHERE id = ?1", CH_ARCH);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void skillAttachmentsAndPreconditionConflictException() {
    var skills = new SkillRegistryStore(db, clock::get);
    var created =
        skills
            .createPositioned(
                "ada", new CreateSkill("ops-guide", "Ops Guide", "v1", "# Ops", false))
            .value();
    var personal =
        skills
            .createPersonalPositioned(
                "fde_bob", new CreateSkill("bob-priv", "Bob Priv", "", "# Bob", false))
            .value();

    var a1 = skills.attachToChannel("fde_ada", CH_OPS, "ops-guide").value();
    assertTrue(a1.created());
    var a2 = skills.attachToChannel("fde_bob", CH_OPS, "ops-guide").value();
    assertFalse(a2.created());
    assertEquals("fde_ada", a2.channelSkill().attachedBy());

    skills.attachToChannel("fde_ada", CH_EXEC, "ops-guide");
    db.execute(
        "INSERT INTO channel_skills (channel_id, skill_id, attached_by, attached_at)"
            + " VALUES (?1, ?2, 'fde_ada', 1)",
        CH_ARCH,
        created.id());

    var adaChannels =
        SkillAttachments.channelsForSkillPositioned(db, "fde_ada", created.id()).value();
    assertEquals(created.id(), adaChannels.skillId());
    assertEquals(
        List.of(CH_EXEC, CH_OPS), adaChannels.channels().stream().map(c -> c.id()).toList());

    var bobChannels =
        SkillAttachments.channelsForSkillPositioned(db, "fde_bob", "ops-guide").value();
    assertEquals(List.of(CH_OPS), bobChannels.channels().stream().map(c -> c.id()).toList());

    assertThrows(
        MessagingNotFoundException.class,
        () -> SkillAttachments.channelsForSkillPositioned(db, "fde_ada", personal.id()));

    var listed = SkillAttachments.listCompanyWithChannelsPositioned(db, "fde_bob").value();
    assertEquals(1, listed.size());
    assertEquals(List.of(CH_OPS), listed.getFirst().channels().stream().map(c -> c.id()).toList());

    var found =
        SkillAttachments.findCompanyWithChannelsPositioned(db, "fde_bob", created.id())
            .orElseThrow();
    assertEquals(List.of(CH_OPS), found.value().channels().stream().map(c -> c.id()).toList());
    assertTrue(
        SkillAttachments.findCompanyWithChannelsPositioned(db, "fde_bob", personal.id()).isEmpty());

    var conflict =
        assertThrows(
            PreconditionConflictException.class,
            () ->
                skills.updatePositioned(
                    "ada", created.id(), new UpdateSkill(null, "stale", null, null, 99, null)));
    assertEquals(1, conflict.currentVersion());
    assertEquals("ada", conflict.updatedBy());
    assertEquals("Ada Lovelace", conflict.updatedByName());
    assertEquals(created.updatedAt(), conflict.updatedAt());
    assertTrue(conflict.seq() >= 0L);

    var versions = skills.listVersionsPositioned(SkillScope.COMPANY, null, created.id()).value();
    assertEquals(1, versions.size());
    assertEquals("Ada Lovelace", versions.getFirst().createdByName());
  }

  @Test
  void connectorVisibilityReauthSinceAndCas() {
    var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    var connectors = new ConnectorStore(db, secrets, clock::get);

    var company =
        connectors
            .createPositioned(
                "ada",
                new CreateConnector(
                    "co-api",
                    "Co API",
                    ConnectorScope.COMPANY,
                    null,
                    null,
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.CONNECTED,
                    Map.of("allowed_hosts", List.of("api.example.com")),
                    Map.of("token", "secret"),
                    List.of(),
                    Map.of()))
            .value();
    var execConn =
        connectors
            .createPositioned(
                "ada",
                new CreateConnector(
                    "exec-api",
                    "Exec API",
                    ConnectorScope.CHANNEL,
                    CH_EXEC,
                    null,
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.NEEDS_REAUTH,
                    Map.of("allowed_hosts", List.of("api.example.com")),
                    Map.of("token", "secret"),
                    List.of(),
                    Map.of()))
            .value();
    var personal =
        connectors
            .createPositioned(
                "bob",
                new CreateConnector(
                    "bob-api",
                    "Bob API",
                    ConnectorScope.PERSON,
                    null,
                    "fde_bob",
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.CONNECTED,
                    Map.of("allowed_hosts", List.of("api.example.com")),
                    Map.of("token", "secret"),
                    List.of(),
                    Map.of()))
            .value();

    assertEquals(T0, execConn.reauthSince());
    assertNull(company.reauthSince());

    assertEquals(
        company.id(),
        connectors.findVisiblePositioned(company.id(), false, "fde_bob").value().id());
    assertEquals(
        execConn.id(),
        connectors.findVisiblePositioned(execConn.id(), false, "fde_ada").value().id());
    assertThrows(
        MessagingNotFoundException.class,
        () -> connectors.findVisiblePositioned(execConn.id(), false, "fde_bob"));
    assertThrows(
        MessagingNotFoundException.class,
        () -> connectors.findVisiblePositioned(personal.id(), false, "fde_ada"));
    assertEquals(
        personal.id(),
        connectors.findVisiblePositioned(personal.id(), true, "fde_bob").value().id());
    assertThrows(
        MessagingNotFoundException.class,
        () -> connectors.findVisiblePositioned(personal.id(), true, "fde_ada"));
    assertThrows(
        MessagingNotFoundException.class,
        () -> connectors.findVisiblePositioned(company.id(), true, "fde_ada"));

    var conflict =
        assertThrows(
            PreconditionConflictException.class,
            () ->
                connectors.updatePositioned(
                    "ada",
                    company.id(),
                    false,
                    "fde_ada",
                    new UpdateConnector("Stale", null, null, null, null, T0.minusSeconds(10))));
    assertNull(conflict.currentVersion());
    assertEquals("ada", conflict.updatedBy());
    assertEquals("Ada Lovelace", conflict.updatedByName());
    assertEquals(company.updatedAt(), conflict.updatedAt());

    assertThrows(
        MessagingNotFoundException.class,
        () ->
            connectors.updatePositioned(
                "bob",
                execConn.id(),
                false,
                "fde_bob",
                new UpdateConnector("Leak", null, null, null, null, T0.minusSeconds(10))),
        "non-member must get 404 before precondition check on channel connector");

    assertTrue(connectors.updateRefreshedCredentials(company.id(), Map.of("token", "rotated")));
    assertEquals(
        company.updatedAt(),
        connectors.findVisiblePositioned(company.id(), false, "fde_ada").value().updatedAt());

    connectors.markNeedsReauth(company.id());
    var needsReauth = connectors.findVisiblePositioned(company.id(), false, "fde_ada").value();
    assertEquals(
        company.updatedAt(),
        needsReauth.updatedAt(),
        "background markNeedsReauth must not bump updated_at or break open edit forms (AP3)");
    assertEquals(company.updatedBy(), needsReauth.updatedBy());
    assertEquals("Ada Lovelace", needsReauth.updatedByName());
    assertEquals(T0, needsReauth.reauthSince());

    assertTrue(connectors.updateRefreshedCredentials(company.id(), Map.of("token", "recovered")));
    var recovered = connectors.findVisiblePositioned(company.id(), false, "fde_ada").value();
    assertEquals(
        company.updatedAt(),
        recovered.updatedAt(),
        "background needs_reauth recovery must not bump updated_at (AP3)");
    assertNull(recovered.reauthSince());

    var disabled =
        connectors
            .updatePositioned(
                "ada",
                company.id(),
                false,
                "fde_ada",
                new UpdateConnector(
                    null, ConnectorStatus.DISABLED, null, null, null, recovered.updatedAt()))
            .value();
    assertNull(disabled.reauthSince());
    assertNotEquals(recovered.updatedAt(), disabled.updatedAt());
  }

  @Test
  void routinesAndTriggersIdempotencyCasAndClears() {
    var routines = new RoutineStore(db, clock::get);
    var triggers = new RoutineTriggerStore(db, clock::get);

    var spec =
        new CreateSpec(
            "triage",
            "Triage",
            "Desc",
            true,
            TriggerKind.WEBHOOK,
            null,
            "UTC",
            CH_OPS,
            "fde_ada",
            "claude-code",
            "Run.",
            ThreadMode.NEW_THREAD,
            0L,
            ApprovalPolicy.AUTO,
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            "cid-1");
    var first = routines.create("fde_ada", spec, true).value();
    assertTrue(first.created());
    assertNotNull(first.webhookSecret());
    assertEquals("ops", first.routine().channelName());
    assertEquals("fde_ada", first.routine().updatedBy());
    assertEquals("Ada Lovelace", first.routine().updatedByName());

    var replay = routines.create("fde_ada", spec, true).value();
    assertFalse(replay.created());
    assertNull(replay.webhookSecret());
    assertEquals(first.routine().id(), replay.routine().id());

    var mismatch =
        assertThrows(
            MessagingConflictException.class,
            () ->
                routines.create(
                    "fde_ada",
                    new CreateSpec(
                        "triage-2",
                        "Other",
                        "",
                        true,
                        TriggerKind.MANUAL,
                        null,
                        "UTC",
                        CH_OPS,
                        "fde_ada",
                        "claude-code",
                        "Run.",
                        ThreadMode.NEW_THREAD,
                        0L,
                        ApprovalPolicy.AUTO,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        "cid-1"),
                    true));
    assertEquals("client_id", mismatch.field());

    var stale =
        assertThrows(
            PreconditionConflictException.class,
            () ->
                routines.update(
                    "fde_ada",
                    first.routine().id(),
                    new UpdateSpec(
                        "Triage",
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        null,
                        T0.minusSeconds(5)),
                    true));
    assertEquals("Ada Lovelace", stale.updatedByName());

    var trigSpec =
        new CreateTriggerSpec(
            TriggerRuleKind.EVENT,
            true,
            null,
            null,
            "task.changed",
            null,
            "review",
            null,
            "Check",
            "tcid-1");
    var t1 = triggers.create("fde_ada", first.routine().id(), trigSpec, true).value();
    assertTrue(t1.created());
    assertEquals(CH_OPS, t1.trigger().eventChannelId());
    var t2 = triggers.create("fde_ada", first.routine().id(), trigSpec, true).value();
    assertFalse(t2.created());
    assertEquals(t1.trigger().id(), t2.trigger().id());

    var cleared =
        triggers
            .update(
                "fde_ada",
                first.routine().id(),
                t1.trigger().id(),
                new UpdateTriggerSpec(null, null, null, null, null, null, null, null, true, true),
                true)
            .value();
    assertNull(cleared.eventStage());
    assertNull(cleared.promptOverride());
  }
}
