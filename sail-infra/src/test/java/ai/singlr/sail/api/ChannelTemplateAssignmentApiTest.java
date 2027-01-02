/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TemplateStore;
import ai.singlr.sail.store.TemplateViews;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.Test;

/**
 * Verifies channel setup and template assignment contracts: {@code template_name} on {@code GET
 * /v1/channels/{c}/setup} and {@code PUT /v1/channels/{c}/template}, ordered {@code
 * foundations.changed} events for {@code kind: "template"}, restricted-member and viewer
 * authorization boundaries, exact field-error remedies, detaching via {@code {"template": null}},
 * and legacy project links without template metadata.
 */
final class ChannelTemplateAssignmentApiTest {

  private static final Instant T0 = Instant.parse("2026-12-31T06:00:00.000Z");
  private static final Duration WAIT = Duration.ofSeconds(5);
  private static final String TEMPLATE_REMEDY =
      "Pass a template slug to assign, or null to detach the channel's template.";

  @Test
  void setupAndAssignReturnTemplateNameEmitFoundationsChangedAndSupportDetach() throws Exception {
    try (var fixture = startFixture()) {
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var outsider = fixture.addPerson("out", "Outsider", "member");
      var chId = createChannel(fixture, ada, "ch-life", "engineering");
      addMember(fixture, ada, chId, bob.id());

      var emptySetup = fixture.send("GET", "/v1/channels/" + chId + "/setup", ada.token(), null);
      assertEquals(200, emptySetup.statusCode(), emptySetup.body());
      var emptySetupBody = YamlUtil.parseMap(emptySetup.body());
      assertFalse(emptySetupBody.containsKey("template"));
      assertFalse(emptySetupBody.containsKey("template_name"));

      try (var live = fixture.openStream("/v1/stream", ada.token());
          var outsiderLive = fixture.openStream("/v1/stream", outsider.token())) {
        live.live(WAIT);
        outsiderLive.live(WAIT);

        assertEquals(
            201,
            fixture
                .send(
                    "POST",
                    "/v1/templates",
                    ada.token(),
                    Map.of("slug", "backend", "name", "Backend Services"))
                .statusCode());
        assertNextTemplateEvent(live, "backend");
        assertNextTemplateEvent(outsiderLive, "backend");

        var memberAssign =
            fixture.send(
                "PUT",
                "/v1/channels/" + chId + "/template",
                bob.token(),
                Map.of("template", "backend"));
        assertEquals(200, memberAssign.statusCode(), memberAssign.body());
        var assignedBody = YamlUtil.parseMap(memberAssign.body());
        assertEquals("backend", assignedBody.get("template"));
        assertEquals("Backend Services", assignedBody.get("template_name"));
        assertNextTemplateEvent(live, "backend");
        assertNextTemplateEvent(outsiderLive, "backend");

        var seqAfterAssign = memberAssign.headers().firstValue("Seq").orElseThrow();
        var replayAssign =
            fixture.send(
                "PUT",
                "/v1/channels/" + chId + "/template",
                bob.token(),
                Map.of("template", "backend"));
        assertEquals(200, replayAssign.statusCode(), replayAssign.body());
        assertEquals(seqAfterAssign, replayAssign.headers().firstValue("Seq").orElseThrow());

        var setupResp = fixture.send("GET", "/v1/channels/" + chId + "/setup", bob.token(), null);
        assertEquals(200, setupResp.statusCode(), setupResp.body());
        var setupBody = YamlUtil.parseMap(setupResp.body());
        assertEquals("backend", setupBody.get("template"));
        assertEquals("Backend Services", setupBody.get("template_name"));

        var renamed =
            fixture.send(
                "PUT", "/v1/templates/backend", ada.token(), Map.of("name", "Core Backend"));
        assertEquals(200, renamed.statusCode(), renamed.body());
        assertNextTemplateEvent(live, "backend");

        var renamedSetup =
            fixture.send("GET", "/v1/channels/" + chId + "/setup", bob.token(), null);
        assertEquals(200, renamedSetup.statusCode(), renamedSetup.body());
        assertEquals("Core Backend", YamlUtil.parseMap(renamedSetup.body()).get("template_name"));

        assertEquals(
            201,
            fixture
                .send(
                    "POST",
                    "/v1/templates",
                    ada.token(),
                    Map.of("slug", "frontend", "name", "Frontend App"))
                .statusCode());
        assertNextTemplateEvent(live, "frontend");

        var switched =
            fixture.send(
                "PUT",
                "/v1/channels/" + chId + "/template",
                bob.token(),
                Map.of("template", "frontend"));
        assertEquals(200, switched.statusCode(), switched.body());
        var switchedBody = YamlUtil.parseMap(switched.body());
        assertEquals("frontend", switchedBody.get("template"));
        assertEquals("Frontend App", switchedBody.get("template_name"));
        assertNextTemplateEvent(live, "backend");
        assertNextTemplateEvent(live, "frontend");

        var detachBody = nullTemplateBody();
        var memberDetach =
            fixture.send("PUT", "/v1/channels/" + chId + "/template", bob.token(), detachBody);
        assertEquals(200, memberDetach.statusCode(), memberDetach.body());
        var detachedMap = YamlUtil.parseMap(memberDetach.body());
        assertFalse(detachedMap.containsKey("template"));
        assertFalse(detachedMap.containsKey("template_name"));
        assertNotNull(detachedMap.get("environment"));
        assertNextTemplateEvent(live, "frontend");

        var seqAfterDetach = memberDetach.headers().firstValue("Seq").orElseThrow();
        var replayDetach =
            fixture.send("PUT", "/v1/channels/" + chId + "/template", bob.token(), detachBody);
        assertEquals(200, replayDetach.statusCode(), replayDetach.body());
        assertEquals(seqAfterDetach, replayDetach.headers().firstValue("Seq").orElseThrow());

        var detachedSetup =
            fixture.send("GET", "/v1/channels/" + chId + "/setup", bob.token(), null);
        assertEquals(200, detachedSetup.statusCode(), detachedSetup.body());
        var detachedSetupMap = YamlUtil.parseMap(detachedSetup.body());
        assertFalse(detachedSetupMap.containsKey("template"));
        assertFalse(detachedSetupMap.containsKey("template_name"));

        var deleted = fixture.send("DELETE", "/v1/templates/backend", ada.token(), null);
        assertEquals(200, deleted.statusCode(), deleted.body());
        assertNextTemplateEvent(live, "backend");

        var setDefault =
            fixture.send("PUT", "/v1/templates/frontend", ada.token(), Map.of("is_default", true));
        assertEquals(200, setDefault.statusCode(), setDefault.body());
        assertNextTemplateEvent(live, "frontend");
      }
    }
  }

  @Test
  void restrictedMemberGetsIndistinguishableNotFoundAcrossTemplateWritesAndReadsChannelSetup()
      throws Exception {
    try (var fixture = startFixture()) {
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var carol = fixture.addPerson("carol", "Carol", "member");
      fixture.fdes().restrict("carol");
      var chId = createChannel(fixture, ada, "ch-scoped", "scoped");
      addMember(fixture, ada, chId, carol.id());

      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of("slug", "secret-tmpl", "name", "Secret Template"))
              .statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of("slug", "allowed-tmpl", "name", "Allowed Template"))
              .statusCode());
      fixture.fdes().grant("carol", "allowed-tmpl");

      var assignSecret =
          fixture.send(
              "PUT",
              "/v1/channels/" + chId + "/template",
              carol.token(),
              Map.of("template", "secret-tmpl"));
      var assignMissing =
          fixture.send(
              "PUT",
              "/v1/channels/" + chId + "/template",
              carol.token(),
              Map.of("template", "missing-tmpl"));
      assertEquals(404, assignSecret.statusCode(), assignSecret.body());
      assertEquals(404, assignMissing.statusCode(), assignMissing.body());
      assertEquals(
          normalizeSlug(assignMissing.body(), "missing-tmpl"),
          normalizeSlug(assignSecret.body(), "secret-tmpl"));

      var updateSecret =
          fixture.send(
              "PUT", "/v1/templates/secret-tmpl", carol.token(), Map.of("name", "Renamed"));
      var updateMissing =
          fixture.send(
              "PUT", "/v1/templates/missing-tmpl", carol.token(), Map.of("name", "Renamed"));
      assertEquals(404, updateSecret.statusCode(), updateSecret.body());
      assertEquals(404, updateMissing.statusCode(), updateMissing.body());
      assertEquals(
          normalizeSlug(updateMissing.body(), "missing-tmpl"),
          normalizeSlug(updateSecret.body(), "secret-tmpl"));

      var deleteSecret = fixture.send("DELETE", "/v1/templates/secret-tmpl", carol.token(), null);
      var deleteMissing = fixture.send("DELETE", "/v1/templates/missing-tmpl", carol.token(), null);
      assertEquals(404, deleteSecret.statusCode(), deleteSecret.body());
      assertEquals(404, deleteMissing.statusCode(), deleteMissing.body());
      assertEquals(
          normalizeSlug(deleteMissing.body(), "missing-tmpl"),
          normalizeSlug(deleteSecret.body(), "secret-tmpl"));

      var assignAllowed =
          fixture.send(
              "PUT",
              "/v1/channels/" + chId + "/template",
              carol.token(),
              Map.of("template", "allowed-tmpl"));
      assertEquals(200, assignAllowed.statusCode(), assignAllowed.body());
      var allowedBody = YamlUtil.parseMap(assignAllowed.body());
      assertEquals("allowed-tmpl", allowedBody.get("template"));
      assertEquals("Allowed Template", allowedBody.get("template_name"));

      var seqAfterAllowed = assignAllowed.headers().firstValue("Seq").orElseThrow();
      var replayAllowed =
          fixture.send(
              "PUT",
              "/v1/channels/" + chId + "/template",
              carol.token(),
              Map.of("template", "allowed-tmpl"));
      assertEquals(200, replayAllowed.statusCode(), replayAllowed.body());
      assertEquals(seqAfterAllowed, replayAllowed.headers().firstValue("Seq").orElseThrow());

      var switchToSecret =
          fixture.send(
              "PUT",
              "/v1/channels/" + chId + "/template",
              carol.token(),
              Map.of("template", "secret-tmpl"));
      assertEquals(404, switchToSecret.statusCode(), switchToSecret.body());
      assertEquals(
          "allowed-tmpl",
          YamlUtil.parseMap(
                  fixture.send("GET", "/v1/channels/" + chId + "/setup", ada.token(), null).body())
              .get("template"));

      var detachAllowed =
          fixture.send(
              "PUT", "/v1/channels/" + chId + "/template", carol.token(), nullTemplateBody());
      assertEquals(200, detachAllowed.statusCode(), detachAllowed.body());
      assertFalse(YamlUtil.parseMap(detachAllowed.body()).containsKey("template"));

      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chId + "/template",
                  ada.token(),
                  Map.of("template", "secret-tmpl"))
              .statusCode());

      var carolSetup = fixture.send("GET", "/v1/channels/" + chId + "/setup", carol.token(), null);
      assertEquals(200, carolSetup.statusCode(), carolSetup.body());
      var carolSetupBody = YamlUtil.parseMap(carolSetup.body());
      assertEquals("secret-tmpl", carolSetupBody.get("template"));
      assertEquals("Secret Template", carolSetupBody.get("template_name"));

      var switchFromInaccessible =
          fixture.send(
              "PUT",
              "/v1/channels/" + chId + "/template",
              carol.token(),
              Map.of("template", "allowed-tmpl"));
      assertEquals(404, switchFromInaccessible.statusCode(), switchFromInaccessible.body());
      assertEquals(assignSecret.body(), switchFromInaccessible.body());

      var detachInaccessible =
          fixture.send(
              "PUT", "/v1/channels/" + chId + "/template", carol.token(), nullTemplateBody());
      assertEquals(404, detachInaccessible.statusCode(), detachInaccessible.body());
      assertEquals(assignSecret.body(), detachInaccessible.body());

      var stillSecret = fixture.send("GET", "/v1/channels/" + chId + "/setup", ada.token(), null);
      assertEquals("secret-tmpl", YamlUtil.parseMap(stillSecret.body()).get("template"));
    }
  }

  @Test
  void viewerIsRefusedUniformlyAtHttpAndStoreBoundariesWhileReadingSetup() throws Exception {
    try (var fixture = startFixture()) {
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var vic = fixture.addPerson("vic", "Vic", "viewer");
      var chId = createChannel(fixture, ada, "ch-viewer", "viewers");
      addMember(fixture, ada, chId, vic.id());

      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of("slug", "backend", "name", "Backend Services"))
              .statusCode());

      var viewerDetachEmpty =
          fixture.send(
              "PUT", "/v1/channels/" + chId + "/template", vic.token(), nullTemplateBody());
      var viewerAssignExisting =
          fixture.send(
              "PUT",
              "/v1/channels/" + chId + "/template",
              vic.token(),
              Map.of("template", "backend"));
      var viewerAssignMissing =
          fixture.send(
              "PUT",
              "/v1/channels/" + chId + "/template",
              vic.token(),
              Map.of("template", "does-not-exist"));
      assertReadOnlyRefusal(viewerDetachEmpty);
      assertReadOnlyRefusal(viewerAssignExisting);
      assertReadOnlyRefusal(viewerAssignMissing);

      var expectedStoreRefusal =
          "Only an admin or someone who may configure templates can change them.";
      var store =
          new TemplateStore(
              fixture.db(),
              new StreamLog(fixture.db(), StreamLog.Listener.NONE),
              new ManualClock(T0, Duration.ofSeconds(1)));
      var viewerActor = new Actor("vic", Role.VIEWER, Actor.Lane.API);
      Actor.run(
          viewerActor,
          () -> {
            assertEquals(
                expectedStoreRefusal,
                assertThrows(
                        MessagingRefusedException.class,
                        () -> store.assignChannel(vic.id(), chId, null))
                    .getMessage());
            assertEquals(
                expectedStoreRefusal,
                assertThrows(
                        MessagingRefusedException.class,
                        () -> store.assignChannel(vic.id(), chId, "backend"))
                    .getMessage());
            assertEquals(
                expectedStoreRefusal,
                assertThrows(
                        MessagingRefusedException.class,
                        () -> store.assignChannel(vic.id(), chId, "does-not-exist"))
                    .getMessage());
            assertEquals(
                expectedStoreRefusal,
                assertThrows(
                        MessagingRefusedException.class,
                        () -> store.update("backend", "New", null, null, null, null, null))
                    .getMessage());
            assertEquals(
                expectedStoreRefusal,
                assertThrows(
                        MessagingRefusedException.class,
                        () -> store.update("does-not-exist", "New", null, null, null, null, null))
                    .getMessage());
            assertEquals(
                expectedStoreRefusal,
                assertThrows(
                        MessagingRefusedException.class, () -> store.delete("backend", vic.id()))
                    .getMessage());
            assertEquals(
                expectedStoreRefusal,
                assertThrows(
                        MessagingRefusedException.class,
                        () -> store.delete("does-not-exist", vic.id()))
                    .getMessage());
          });

      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chId + "/template",
                  ada.token(),
                  Map.of("template", "backend"))
              .statusCode());

      var viewerSetup = fixture.send("GET", "/v1/channels/" + chId + "/setup", vic.token(), null);
      assertEquals(200, viewerSetup.statusCode(), viewerSetup.body());
      var viewerSetupBody = YamlUtil.parseMap(viewerSetup.body());
      assertEquals("backend", viewerSetupBody.get("template"));
      assertEquals("Backend Services", viewerSetupBody.get("template_name"));
    }
  }

  @Test
  void invalidTemplatePayloadsReturnExactFieldErrorAndPreserveExistingBinding() throws Exception {
    try (var fixture = startFixture()) {
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var chId = createChannel(fixture, ada, "ch-valid", "validation");

      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of("slug", "backend", "name", "Backend Services"))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chId + "/template",
                  ada.token(),
                  Map.of("template", "backend"))
              .statusCode());

      var missingKey =
          fixture.send("PUT", "/v1/channels/" + chId + "/template", ada.token(), Map.of());
      assertExactTemplateFieldError(
          missingKey, "template is required (string slug or null).", TEMPLATE_REMEDY);

      var emptyString =
          fixture.send(
              "PUT", "/v1/channels/" + chId + "/template", ada.token(), Map.of("template", ""));
      assertExactTemplateFieldError(
          emptyString, "template must be a non-blank template slug or null.", TEMPLATE_REMEDY);

      var blankString =
          fixture.send(
              "PUT", "/v1/channels/" + chId + "/template", ada.token(), Map.of("template", " \t "));
      assertExactTemplateFieldError(
          blankString, "template must be a non-blank template slug or null.", TEMPLATE_REMEDY);

      var nonString =
          fixture.send(
              "PUT", "/v1/channels/" + chId + "/template", ada.token(), Map.of("template", 123));
      assertExactTemplateFieldError(
          nonString, "template must be a non-blank template slug or null.", TEMPLATE_REMEDY);

      var afterInvalid = fixture.send("GET", "/v1/channels/" + chId + "/setup", ada.token(), null);
      var afterBody = YamlUtil.parseMap(afterInvalid.body());
      assertEquals("backend", afterBody.get("template"));
      assertEquals("Backend Services", afterBody.get("template_name"));
    }
  }

  @Test
  void outsiderAndArchivedAssignedChannelReturnNotFound() throws Exception {
    try (var fixture = startFixture()) {
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var outsider = fixture.addPerson("out", "Outsider", "member");
      var chId = createChannel(fixture, ada, "ch-arch", "archival");

      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of("slug", "backend", "name", "Backend Services"))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chId + "/template",
                  ada.token(),
                  Map.of("template", "backend"))
              .statusCode());

      assertEquals(
          404,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chId + "/template",
                  outsider.token(),
                  Map.of("template", "backend"))
              .statusCode());
      assertEquals(
          404,
          fixture
              .send("GET", "/v1/channels/" + chId + "/setup", outsider.token(), null)
              .statusCode());

      assertEquals(
          204,
          fixture
              .send("POST", "/v1/channels/" + chId + ":archive", ada.token(), Map.of())
              .statusCode());
      assertEquals(
          404,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chId + "/template",
                  ada.token(),
                  Map.of("template", "backend"))
              .statusCode());
      assertEquals(
          404,
          fixture
              .send("PUT", "/v1/channels/" + chId + "/template", ada.token(), nullTemplateBody())
              .statusCode());
      assertEquals(
          404,
          fixture.send("GET", "/v1/channels/" + chId + "/setup", ada.token(), null).statusCode());
    }
  }

  @Test
  void legacyProjectLinkWithoutTemplateMetadataMatchesCatalogAndFallsBackToSlug() throws Exception {
    try (var fixture = startFixture()) {
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var chId = createChannel(fixture, ada, "ch-legacy", "legacy");

      var projects = new ProjectStore(fixture.db());
      var def =
          new ProjectDefinition(
              "legacy-box", null, null, null, List.of(), null, List.of(), Map.of(), Map.of(), null);
      Actor.run(Actor.system(), () -> projects.upsert(def));
      fixture.db().execute("DELETE FROM templates WHERE slug = 'legacy-box'");
      fixture
          .db()
          .execute(
              "INSERT INTO channel_environments (channel_id, project, shown_seq) VALUES (?1, ?2,"
                  + " 0)",
              chId,
              "legacy-box");

      var catalog = fixture.send("GET", "/v1/templates/legacy-box", ada.token(), null);
      assertEquals(200, catalog.statusCode(), catalog.body());
      var catalogBody = YamlUtil.parseMap(catalog.body());
      assertEquals("legacy-box", catalogBody.get("slug"));
      assertEquals("legacy-box", catalogBody.get("name"));

      var setup = fixture.send("GET", "/v1/channels/" + chId + "/setup", ada.token(), null);
      assertEquals(200, setup.statusCode(), setup.body());
      var setupBody = YamlUtil.parseMap(setup.body());
      assertEquals("legacy-box", setupBody.get("template"));
      assertEquals("legacy-box", setupBody.get("template_name"));

      var replayAssign =
          fixture.send(
              "PUT",
              "/v1/channels/" + chId + "/template",
              ada.token(),
              Map.of("template", "legacy-box"));
      assertEquals(200, replayAssign.statusCode(), replayAssign.body());
      var assignBody = YamlUtil.parseMap(replayAssign.body());
      assertEquals("legacy-box", assignBody.get("template"));
      assertEquals("legacy-box", assignBody.get("template_name"));

      fixture
          .db()
          .execute(
              "INSERT INTO templates (slug, name, description, is_default, created_at, updated_at)"
                  + " VALUES ('legacy-box', ' \t ', '', 0, '2026-12-31T06:00:00Z',"
                  + " '2026-12-31T06:00:00Z')");
      assertEquals(
          "legacy-box",
          YamlUtil.parseMap(
                  fixture.send("GET", "/v1/templates/legacy-box", ada.token(), null).body())
              .get("name"));
      assertEquals(
          "legacy-box",
          YamlUtil.parseMap(
                  fixture.send("GET", "/v1/channels/" + chId + "/setup", ada.token(), null).body())
              .get("template_name"));
      assertEquals(
          "legacy-box",
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "PUT",
                          "/v1/channels/" + chId + "/template",
                          ada.token(),
                          Map.of("template", "legacy-box"))
                      .body())
              .get("template_name"));
    }
  }

  @Test
  void assignChannelTemplateRollsBackBindingAndStreamWhenPostWriteRenderFails() throws Exception {
    try (var fixture = startFixture()) {
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var chId = createChannel(fixture, ada, "ch-atom", "atomicity");

      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of("slug", "backend", "name", "Backend Services"))
              .statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of("slug", "frontend", "name", "Frontend App"))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chId + "/template",
                  ada.token(),
                  Map.of("template", "backend"))
              .statusCode());

      var seqBefore = StreamLog.position(fixture.db());
      var clock = new ManualClock(T0, Duration.ofSeconds(1));
      var streamLog = new StreamLog(fixture.db(), StreamLog.Listener.NONE);
      var templates = new TemplateStore(fixture.db(), streamLog, clock);
      var environments = new EnvironmentStore(fixture.db(), streamLog, clock);
      var failingFacts =
          new EnvironmentStore.Facts() {
            @Override
            public Optional<EnvironmentStore.Template> template(
                String project, ProjectDefinition definition) {
              throw new IllegalStateException("forced render failure");
            }

            @Override
            public Optional<EnvironmentStore.Sizing> sizing(String project) {
              return Optional.empty();
            }

            @Override
            public void resizes(String project, ProjectDefinition.Resources from) {}

            @Override
            public Optional<EnvironmentStore.Failure> failure(String project) {
              return Optional.empty();
            }

            @Override
            public void asks(String project, String builder, Instant at) {}
          };

      var adminActor = new Actor("ada", Role.ADMIN, Actor.Lane.API);
      var boom =
          Actor.call(
              adminActor,
              () ->
                  assertThrows(
                      IllegalStateException.class,
                      () ->
                          TemplateViews.assignChannelTemplate(
                              templates, environments, ada.id(), chId, "frontend", failingFacts)));
      assertEquals("forced render failure", boom.getMessage());
      assertEquals(seqBefore, StreamLog.position(fixture.db()));
      var afterRollback = fixture.send("GET", "/v1/channels/" + chId + "/setup", ada.token(), null);
      var afterBody = YamlUtil.parseMap(afterRollback.body());
      assertEquals("backend", afterBody.get("template"));
      assertEquals("Backend Services", afterBody.get("template_name"));
    }
  }

  private static MessagingServerFixture startFixture() throws Exception {
    var fixture =
        MessagingServerFixture.start(
            new ManualClock(T0, Duration.ofSeconds(1)),
            SailApiServer.PrivateNetwork.NONE,
            Environments::withoutEngine);
    fixture.skipDefaultRoutineSeed();
    return fixture;
  }

  private static String createChannel(
      MessagingServerFixture fixture,
      MessagingServerFixture.Caller actor,
      String clientId,
      String name)
      throws Exception {
    var resp =
        fixture.send(
            "POST", "/v1/channels", actor.token(), Map.of("client_id", clientId, "name", name));
    assertEquals(201, resp.statusCode(), resp.body());
    return YamlUtil.parseMap(resp.body()).get("id").toString();
  }

  private static void addMember(
      MessagingServerFixture fixture,
      MessagingServerFixture.Caller admin,
      String channelId,
      String personId)
      throws Exception {
    var resp =
        fixture.send(
            "POST",
            "/v1/channels/" + channelId + "/members",
            admin.token(),
            Map.of("id", personId));
    assertEquals(201, resp.statusCode(), resp.body());
  }

  private static Map<String, Object> nullTemplateBody() {
    var body = new LinkedHashMap<String, Object>();
    body.put("template", null);
    return body;
  }

  private static String normalizeSlug(String body, String slug) {
    return body.replace(slug, "<slug>");
  }

  @SuppressWarnings("unchecked")
  private static void assertReadOnlyRefusal(HttpResponse<String> response) {
    assertEquals(403, response.statusCode(), response.body());
    var err = (Map<String, Object>) YamlUtil.parseMap(response.body()).get("error");
    assertEquals("read_only_credential", err.get("code"));
  }

  @SuppressWarnings("unchecked")
  private static void assertExactTemplateFieldError(
      HttpResponse<String> response, String expectedMessage, String expectedRemedy) {
    assertEquals(422, response.statusCode(), response.body());
    var err = (Map<String, Object>) YamlUtil.parseMap(response.body()).get("error");
    assertEquals("invalid_request", err.get("code"));
    var fieldErrors = (List<Map<String, Object>>) err.get("field_errors");
    assertEquals(
        List.of(Map.of("field", "template", "message", expectedMessage, "remedy", expectedRemedy)),
        fieldErrors);
  }

  private static void assertNextTemplateEvent(
      MessagingServerFixture.SseStream stream, String expectedSlug) throws Exception {
    var frame =
        stream.nextMatching(
            f ->
                "foundations.changed".equals(f.json().get("type"))
                    && "template".equals(((Map<?, ?>) f.json().get("object")).get("kind")),
            WAIT,
            "foundations.changed for template " + expectedSlug);
    var obj = (Map<?, ?>) frame.json().get("object");
    assertEquals(expectedSlug, obj.get("id"));
  }
}
