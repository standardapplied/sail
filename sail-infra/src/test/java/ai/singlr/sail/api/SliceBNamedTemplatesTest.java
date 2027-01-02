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
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ChannelComputers;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.TemplateEdits;
import ai.singlr.sail.store.TemplateStore;
import ai.singlr.sail.store.TemplateTypists;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;

/**
 * End-to-end HTTP and store coverage for Slice B: first-class named, shareable sandbox templates
 * ({@code /v1/templates*}), N:1 channel assignment ({@code PUT /v1/channels/{channel}/template}),
 * multi-channel fan-out, direct template build/edit/terminal lifecycle, and per-thread template
 * overrides ({@code POST /v1/channels/{channel}/threads}).
 */
class SliceBNamedTemplatesTest {

  private static final Instant AT = Instant.parse("2026-12-27T12:00:00Z");

  @Test
  @SuppressWarnings("unchecked")
  void namedTemplateCrudSharingFanOutAndThreadOverrideWorkEndToEnd() throws Exception {
    var clock = Clock.fixed(AT, ZoneOffset.UTC);
    var resized = new ArrayList<String>();
    var envs = new AtomicReference<Environments>();
    var box = new FakeTemplates(clock);
    try (var fixture =
        MessagingServerFixture.start(
            clock,
            TurnWireGoldens.door(),
            stores -> {
              envs.set(
                  new Environments(
                      stores,
                      new EnvironmentTemplates(box.reader()),
                      new EnvironmentSizes(
                          def -> {
                            resized.add(def.name());
                            return List.of();
                          }),
                      box,
                      Runnable::run,
                      id -> {}));
              return envs.get();
            })) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var carol = fixture.addPerson("carol", "Carol", "member");
      fixture.fdes().restrict("carol");
      var viewer = fixture.addPerson("vic", "Vic", "viewer");

      // Create two channels
      var chEng = createChannel(fixture, ada, "c-eng", "engineering");
      var chOps = createChannel(fixture, ada, "c-ops", "operations");
      fixture.send(
          "POST", "/v1/channels/" + chEng + "/members", ada.token(), Map.of("id", bob.id()));
      fixture.send(
          "POST", "/v1/channels/" + chOps + "/members", ada.token(), Map.of("id", bob.id()));

      // 404 / 405 router boundary checks
      assertEquals(404, fixture.send("GET", "/v1/templates/a/b/c", ada.token(), null).statusCode());
      assertEquals(405, fixture.send("PATCH", "/v1/templates", ada.token(), Map.of()).statusCode());
      assertEquals(
          404, fixture.send("GET", "/v1/templates/missing", ada.token(), null).statusCode());

      // Viewer / scoped member cannot create
      assertEquals(
          403,
          fixture
              .send("POST", "/v1/templates", viewer.token(), Map.of("slug", "nope", "name", "Nope"))
              .statusCode());
      assertEquals(
          403,
          fixture
              .send("POST", "/v1/templates", carol.token(), Map.of("slug", "nope", "name", "Nope"))
              .statusCode());
      // Non-admin member cannot set is_default=true
      assertEquals(
          403,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  bob.token(),
                  Map.of("slug", "bob-def", "is_default", true))
              .statusCode());

      // Slug > 52 chars rejected
      assertEquals(
          422,
          fixture
              .send("POST", "/v1/templates", ada.token(), Map.of("slug", "a".repeat(53)))
              .statusCode());

      // Create named template "backend"
      var createdRes =
          fixture.send(
              "POST",
              "/v1/templates",
              ada.token(),
              Map.of(
                  "slug",
                  "backend",
                  "name",
                  "Backend Stack",
                  "description",
                  "Java + Postgres",
                  "repositories",
                  List.of(Map.of("url", "https://github.com/acme/api.git", "path", "api")),
                  "computer",
                  Map.of("cpu", 4, "memory", "8GB", "disk", "50GB")));
      assertEquals(201, createdRes.statusCode());
      var created = YamlUtil.parseMap(createdRes.body());
      assertEquals("backend", created.get("slug"));
      assertEquals("Backend Stack", created.get("name"));
      assertEquals("Java + Postgres", created.get("description"));
      assertEquals(false, created.get("is_default"));
      assertEquals(List.of(), created.get("channels"));
      var tag = created.get("tag").toString();

      // Duplicate slug -> 409
      assertEquals(
          409,
          fixture
              .send("POST", "/v1/templates", ada.token(), Map.of("slug", "backend"))
              .statusCode());

      // Create a default template (admin)
      var defRes =
          fixture.send(
              "POST",
              "/v1/templates",
              ada.token(),
              Map.of("slug", "company-base", "name", "Company Base", "is_default", true));
      assertEquals(201, defRes.statusCode());
      assertEquals(true, YamlUtil.parseMap(defRes.body()).get("is_default"));

      // List returns default first, then alphabetical
      var listRes = fixture.send("GET", "/v1/templates", bob.token(), null);
      assertEquals(200, listRes.statusCode());
      var listed = (List<Map<String, Object>>) YamlUtil.parseMap(listRes.body()).get("templates");
      assertEquals(2, listed.size());
      assertEquals("company-base", listed.get(0).get("slug"));
      assertEquals("backend", listed.get(1).get("slug"));

      // Assign BOTH channels to "backend" (N:1 sharing!)
      var badAssign =
          fixture.send("PUT", "/v1/channels/" + chEng + "/template", ada.token(), Map.of());
      assertEquals(422, badAssign.statusCode());
      assertEquals(
          404,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chEng + "/template",
                  ada.token(),
                  Map.of("template", "ghost"))
              .statusCode());

      var assignEng =
          fixture.send(
              "PUT",
              "/v1/channels/" + chEng + "/template",
              ada.token(),
              Map.of("template", "backend"));
      assertEquals(200, assignEng.statusCode());
      assertEquals("backend", YamlUtil.parseMap(assignEng.body()).get("template"));

      var assignOps =
          fixture.send(
              "PUT",
              "/v1/channels/" + chOps + "/template",
              ada.token(),
              Map.of("template", "backend"));
      assertEquals(200, assignOps.statusCode());

      var detail =
          YamlUtil.parseMap(fixture.send("GET", "/v1/templates/backend", ada.token(), null).body());
      var boundChannels = (List<String>) detail.get("channels");
      assertEquals(2, boundChannels.size());
      assertTrue(boundChannels.contains(chEng));
      assertTrue(boundChannels.contains(chOps));

      // Viewer gets empty template list & 404 on detail; scoped member only sees granted templates
      assertEquals(
          List.of(),
          YamlUtil.parseMap(fixture.send("GET", "/v1/templates", viewer.token(), null).body())
              .get("templates"));
      assertEquals(
          404, fixture.send("GET", "/v1/templates/backend", viewer.token(), null).statusCode());
      assertEquals(
          List.of(),
          YamlUtil.parseMap(fixture.send("GET", "/v1/templates", carol.token(), null).body())
              .get("templates"));
      assertEquals(
          404, fixture.send("GET", "/v1/templates/backend", carol.token(), null).statusCode());

      // Channel privacy: bob is only in chEng & chOps; a private channel chPriv is hidden from bob
      var chPriv = createChannel(fixture, ada, "c-priv", "secret-ops");
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chPriv + "/template",
                  ada.token(),
                  Map.of("template", "backend"))
              .statusCode());
      var detailForBob =
          YamlUtil.parseMap(fixture.send("GET", "/v1/templates/backend", bob.token(), null).body());
      var bobChannels = (List<String>) detailForBob.get("channels");
      assertEquals(2, bobChannels.size());
      assertFalse(bobChannels.contains(chPriv), "unjoined channel must not leak to non-member");
      var detachPriv = new LinkedHashMap<String, Object>();
      detachPriv.put("template", null);
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/channels/" + chPriv + "/template", ada.token(), detachPriv)
              .statusCode());
      assertTrue(
          countEnvironmentChanged(fixture, chPriv) >= 1,
          "detaching channel emits environment.changed");

      // Update template: validation, explicit null, missing If-Match & stale If-Match
      assertEquals(
          422, fixture.send("PUT", "/v1/templates/backend", ada.token(), Map.of()).statusCode());
      var nullName = new LinkedHashMap<String, Object>();
      nullName.put("name", null);
      assertEquals(
          422, fixture.send("PUT", "/v1/templates/backend", ada.token(), nullName).statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PUT",
                  "/v1/templates/backend",
                  ada.token(),
                  Map.of("computer", Map.of("cpu", 4, "memory", "8GB", "disk", "50GB")))
              .statusCode(),
          "If-Match is required when changing repositories or computer");
      assertEquals(
          412,
          fixture
              .send(
                  "PUT",
                  "/v1/templates/backend",
                  ada.token(),
                  Map.of("name", "Stale"),
                  "wrong-etag")
              .statusCode());
      // Explicit {"description": null} clears description to "" without firing environment.changed
      var clearDesc = new LinkedHashMap<String, Object>();
      clearDesc.put("description", null);
      var envEventsBeforeMeta =
          countEnvironmentChanged(fixture, chEng) + countEnvironmentChanged(fixture, chOps);
      var clearedRes = fixture.send("PUT", "/v1/templates/backend", ada.token(), clearDesc);
      assertEquals(200, clearedRes.statusCode());
      assertEquals("", YamlUtil.parseMap(clearedRes.body()).get("description"));
      assertEquals(
          envEventsBeforeMeta,
          countEnvironmentChanged(fixture, chEng) + countEnvironmentChanged(fixture, chOps),
          "metadata-only update must not emit redundant environment.changed");
      // Cannot unset default directly -> 409
      assertEquals(
          409,
          fixture
              .send("PUT", "/v1/templates/company-base", ada.token(), Map.of("is_default", false))
              .statusCode());

      // Update template metadata + size -> resizes + fans out environment.changed to both channels!
      var eventsBefore =
          countEnvironmentChanged(fixture, chEng) + countEnvironmentChanged(fixture, chOps);
      var updateRes =
          fixture.send(
              "PUT",
              "/v1/templates/backend",
              ada.token(),
              Map.of(
                  "name",
                  "Backend v2",
                  "description",
                  "Updated description",
                  "computer",
                  Map.of("cpu", 8, "memory", "16GB", "disk", "80GB")),
              tag);
      assertEquals(200, updateRes.statusCode());
      var updated = YamlUtil.parseMap(updateRes.body());
      assertEquals("Backend v2", updated.get("name"));
      assertEquals("Updated description", updated.get("description"));
      assertEquals(List.of("backend"), resized);
      var eventsAfter =
          countEnvironmentChanged(fixture, chEng) + countEnvironmentChanged(fixture, chOps);
      assertTrue(
          eventsAfter >= eventsBefore + 2, "both bound channels received environment.changed");

      // Cannot delete default template or a template still bound to channels
      assertEquals(
          409,
          fixture.send("DELETE", "/v1/templates/company-base", ada.token(), null).statusCode());
      assertEquals(
          409, fixture.send("DELETE", "/v1/templates/backend", ada.token(), null).statusCode());

      // Per-thread template override: thread in chEng explicitly overrides to "company-base"
      assertEquals(
          404,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + chEng + "/threads",
                  ada.token(),
                  Map.of(
                      "client_id",
                      "th-bad-tpl",
                      "title",
                      "Bad",
                      "text",
                      "hi",
                      "template",
                      "no-such-template"))
              .statusCode());
      var thRes =
          fixture.send(
              "POST",
              "/v1/channels/" + chEng + "/threads",
              ada.token(),
              Map.of(
                  "client_id",
                  "th-override",
                  "title",
                  "Override",
                  "text",
                  "Investigate base image",
                  "template",
                  "company-base"));
      assertEquals(201, thRes.statusCode());
      var threadId = YamlUtil.parseMap(thRes.body()).get("id").toString();

      // Idempotent replay with same template -> 200; different template -> 409
      assertEquals(
          200,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + chEng + "/threads",
                  ada.token(),
                  Map.of(
                      "client_id",
                      "th-override",
                      "title",
                      "Override",
                      "text",
                      "Investigate base image",
                      "template",
                      "company-base"))
              .statusCode());
      assertEquals(
          409,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + chEng + "/threads",
                  ada.token(),
                  Map.of(
                      "client_id",
                      "th-override",
                      "title",
                      "Override",
                      "text",
                      "Investigate base image",
                      "template",
                      "backend"))
              .statusCode());

      // ComputerStore resolves the thread's explicit template override ahead of channel's template,
      // and never leaks channel/default template_current onto an unbuilt override!
      fixture
          .db()
          .execute(
              "UPDATE channel_environments SET template_current = 'v9' WHERE channel_id = ?1",
              chEng);
      var computerStore = new ComputerStore(fixture.db(), fixture.stores().streamLog(), clock);
      var owned = computerStore.owned(ada.id(), threadId, "not owner").value();
      assertEquals("company-base", owned.project());
      assertEquals(null, owned.templateCurrent(), "unbuilt override must not leak channel version");

      // ChannelComputers.owns recognizes a sandbox running on a per-thread template override
      fixture
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, since)"
                  + " VALUES (?1, 'company-base', 'cb-t-1', 'running', 1)",
              threadId);
      assertTrue(
          new ChannelComputers(fixture.db()).owns("ada", "company-base", "cb-t-1", threadId),
          "per-thread override sandbox must be owned by thread owner");
      fixture.db().execute("DELETE FROM thread_computers WHERE thread_id = ?1", threadId);

      // Delete refuses when a thread explicitly selects template even with no thread_computers row
      var tempTpl = fixture.send("POST", "/v1/templates", ada.token(), Map.of("slug", "ephemeral"));
      assertEquals(201, tempTpl.statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + chEng + "/threads",
                  ada.token(),
                  Map.of(
                      "client_id",
                      "th-ephemeral",
                      "title",
                      "Ephemeral",
                      "text",
                      "hi",
                      "template",
                      "ephemeral"))
              .statusCode());
      assertEquals(
          409, fixture.send("DELETE", "/v1/templates/ephemeral", ada.token(), null).statusCode());

      // ProjectStore.rename updates default_template, templates, template_edits, threads.template
      Acting.as(
          "ada",
          () -> {
            var ps = new ProjectStore(fixture.db());
            var renamedDef =
                ps.findByName("company-base").orElseThrow().definition().withName("base-v2");
            ps.rename("company-base", "base-v2", renamedDef);
          });
      assertEquals(
          "base-v2",
          DefaultCompanyTemplate.find(fixture.db()).orElseThrow().project(),
          "renaming the active default template updates default_template.project");
      assertEquals(
          "base-v2",
          fixture
              .db()
              .queryOne("SELECT template FROM threads WHERE id = ?1", r -> r.text(0), threadId)
              .orElseThrow());

      // Detach both channels from "backend" (template: null) -> now delete succeeds!
      var detachBody = new LinkedHashMap<String, Object>();
      detachBody.put("template", null);
      var engEventsBeforeDetach = countEnvironmentChanged(fixture, chEng);
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/channels/" + chEng + "/template", ada.token(), detachBody)
              .statusCode());
      var engEventsAfterDetach = countEnvironmentChanged(fixture, chEng);
      assertTrue(
          engEventsAfterDetach > engEventsBeforeDetach,
          "detaching a linked channel emits environment.changed");
      // Detaching an already-unlinked channel is a clean no-op (no spurious environment.changed)
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/channels/" + chEng + "/template", ada.token(), detachBody)
              .statusCode());
      assertEquals(
          engEventsAfterDetach,
          countEnvironmentChanged(fixture, chEng),
          "no-op detach must not emit spurious environment.changed");
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/channels/" + chOps + "/template", ada.token(), detachBody)
              .statusCode());
      var deleteRes = fixture.send("DELETE", "/v1/templates/backend", ada.token(), null);
      assertEquals(200, deleteRes.statusCode());
      assertEquals(true, YamlUtil.parseMap(deleteRes.body()).get("deleted"));
      assertEquals(
          404, fixture.send("GET", "/v1/templates/backend", ada.token(), null).statusCode());
    }
  }

  @Test
  void directTemplateBuildEditSaveDiscardTakeOverAndTerminalTicketWork() throws Exception {
    var clock = Clock.fixed(AT, ZoneOffset.UTC);
    var box = new FakeTemplates(clock);
    var envs = new AtomicReference<Environments>();
    try (var fixture =
        MessagingServerFixture.start(
            clock,
            TurnWireGoldens.door(),
            stores -> {
              envs.set(
                  new Environments(
                      stores,
                      new EnvironmentTemplates(box.reader()),
                      new EnvironmentSizes(def -> List.of()),
                      box,
                      Runnable::run,
                      id -> {}));
              return envs.get();
            })) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var erin = fixture.addPerson("erin", "Erin", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");

      // Create standalone named template (NOT bound to any channel!)
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of(
                      "slug",
                      "ml-gpu",
                      "name",
                      "ML GPU",
                      "computer",
                      Map.of("cpu", 4, "memory", "8GB", "disk", "50GB")))
              .statusCode());
      var def = new ProjectStore(fixture.db()).findByName("ml-gpu").orElseThrow().definition();
      box.hold(def, null);
      envs.get().pass();

      // Non-admin refused on build
      assertEquals(
          403,
          fixture.send("POST", "/v1/templates/ml-gpu:build", bob.token(), Map.of()).statusCode());

      // Build -> 202
      var buildRes = fixture.send("POST", "/v1/templates/ml-gpu:build", ada.token(), Map.of());
      assertEquals(202, buildRes.statusCode());
      assertEquals("ml-gpu", YamlUtil.parseMap(buildRes.body()).get("slug"));

      // Hold a ready version so we can edit -> ticket -> take-over -> save -> edit -> discard
      box.hold(def, "v1");
      envs.get().pass();

      // Open edit -> 202; repeat open by same editor -> 200
      assertEquals(
          202,
          fixture.send("POST", "/v1/templates/ml-gpu:edit", ada.token(), Map.of()).statusCode());
      assertEquals(
          200,
          fixture.send("POST", "/v1/templates/ml-gpu:edit", ada.token(), Map.of()).statusCode());

      // Terminal ticket for editor -> 201
      var ticketRes =
          fixture.send("POST", "/v1/templates/ml-gpu/terminal:ticket", ada.token(), Map.of());
      assertEquals(201, ticketRes.statusCode());
      assertNotNull(YamlUtil.parseMap(ticketRes.body()).get("ticket"));

      // Take-over by Erin -> 202
      assertEquals(
          202,
          fixture
              .send(
                  "POST", "/v1/templates/ml-gpu:take-over", erin.token(), Map.of("from", ada.id()))
              .statusCode());

      // Save by Erin -> 202
      assertEquals(
          202,
          fixture
              .send(
                  "POST",
                  "/v1/templates/ml-gpu:save",
                  erin.token(),
                  Map.of("note", "Installed CUDA tools"))
              .statusCode());

      // Open again & discard -> 202
      assertEquals(
          202,
          fixture.send("POST", "/v1/templates/ml-gpu:edit", ada.token(), Map.of()).statusCode());
      assertEquals(
          202,
          fixture.send("POST", "/v1/templates/ml-gpu:discard", ada.token(), Map.of()).statusCode());
    }
  }

  @Test
  void templateVerbsWithoutEngineReturnContainerErrorAndActiveSandboxBlocksDelete()
      throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of(
                      "slug",
                      "solo",
                      "computer",
                      Map.of("cpu", 2, "memory", "4GB", "disk", "20GB")))
              .statusCode());

      // Without engine, :build returns 500 container_error
      var noEngine = fixture.send("POST", "/v1/templates/solo:build", ada.token(), Map.of());
      assertEquals(500, noEngine.statusCode());
      assertEquals(
          "container_error",
          ((Map<?, ?>) YamlUtil.parseMap(noEngine.body()).get("error")).get("code"));

      // Backing an active sandbox blocks deletion (409)
      var ch = createChannel(fixture, ada, "c-solo", "general");
      var th =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + ch + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id", "th-1", "title", "T", "text", "hi", "template", "solo"))
                      .body())
              .get("id")
              .toString();
      fixture
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, since)"
                  + " VALUES (?1, 'solo', 'solo-t-1', 'running', 1)",
              th);
      assertEquals(
          409, fixture.send("DELETE", "/v1/templates/solo", ada.token(), null).statusCode());

      // Confirm resize abandonment on stale update error path
      var badRes =
          fixture.send(
              "PUT",
              "/v1/templates/solo",
              ada.token(),
              Map.of("computer", Map.of("cpu", 4, "memory", "8GB", "disk", "40GB")),
              "stale-tag");
      assertEquals(412, badRes.statusCode());
      assertFalse(badRes.body().isBlank());
    }
  }

  @Test
  void customDefaultSyncWakesWithoutDuplicateComputerChangedAndCrossChannelTakeOverWorks()
      throws Exception {
    var clock = Clock.fixed(AT, ZoneOffset.UTC);
    var box = new FakeTemplates(clock);
    var envs = new AtomicReference<Environments>();
    var woken = new ArrayList<String>();
    try (var fixture =
        MessagingServerFixture.start(
            clock,
            TurnWireGoldens.door(),
            stores -> {
              envs.set(
                  new Environments(
                      stores,
                      new EnvironmentTemplates(box.reader()),
                      new EnvironmentSizes(def -> List.of()),
                      box,
                      Runnable::run,
                      woken::add));
              return envs.get();
            })) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var erin = fixture.addPerson("erin", "Erin", "admin");
      var chA = createChannel(fixture, ada, "c-a", "chan-a");
      var chB = createChannel(fixture, ada, "c-b", "chan-b");
      var chUnlinked = createChannel(fixture, ada, "c-unlinked", "unlinked");

      // Create custom default template & assign chA + chB to it
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of(
                      "slug",
                      "custom-def",
                      "is_default",
                      true,
                      "computer",
                      Map.of("cpu", 4, "memory", "8GB", "disk", "50GB")))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chA + "/template",
                  ada.token(),
                  Map.of("template", "custom-def"))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chB + "/template",
                  ada.token(),
                  Map.of("template", "custom-def"))
              .statusCode());

      // Create a thread in chUnlinked with a live computer on custom-def AND a waiting agent turn
      var thUnlinked =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chUnlinked + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "th-wait",
                              "title",
                              "Waiting",
                              "text",
                              "hello",
                              "agent",
                              "claude-code"))
                      .body())
              .get("id")
              .toString();
      fixture
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, since)"
                  + " VALUES (?1, 'custom-def', 'cd-t-1', 'running', 1)",
              thUnlinked);

      // Build version v1 on custom-def -> pass() updates default_template, wakes thUnlinked,
      // emits environment.changed for chA & chB BEFORE computer.changed, and emits computer.changed
      // ONCE!
      var def = new ProjectStore(fixture.db()).findByName("custom-def").orElseThrow().definition();
      var seqBefore = fixture.stores().streamLog().position();
      box.hold(def, "v1");
      envs.get().pass();

      assertEquals(
          "v1",
          DefaultCompanyTemplate.find(fixture.db()).orElseThrow().templateCurrent(),
          "custom default template version synced into default_template");
      assertTrue(woken.contains(thUnlinked), "waiting thread on custom default template woken");
      var types =
          fixture
              .db()
              .query(
                  "SELECT type FROM stream_events WHERE seq > ?1 ORDER BY seq",
                  r -> r.text(0),
                  seqBefore);
      assertEquals(
          List.of("environment.changed", "environment.changed", "computer.changed"),
          types,
          "all bound channels get environment.changed before one computer.changed (no duplicates)");

      // Cross-channel take-over: Ada opens edit in chA (Erin is NOT in chA),
      // Erin takes over via POST /v1/templates/custom-def:take-over -> channel_id cleared -> Erin
      // can type!
      assertEquals(
          202,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + chA + "/environment/template:edit",
                  ada.token(),
                  Map.of())
              .statusCode());
      assertEquals(
          202,
          fixture
              .send(
                  "POST",
                  "/v1/templates/custom-def:take-over",
                  erin.token(),
                  Map.of("from", ada.id()))
              .statusCode());
      assertEquals(
          null,
          new TemplateEdits(fixture.db()).find("custom-def").orElseThrow().channelId(),
          "direct template take-over clears originating channel_id");
      assertTrue(
          new TemplateTypists(fixture.db())
              .typing(
                  new ai.singlr.sail.identity.Actor(
                      "erin",
                      ai.singlr.sail.identity.Role.ADMIN,
                      ai.singlr.sail.identity.Actor.Lane.API),
                  "custom-def")
              .isPresent(),
          "admin outside originating channel can type after direct take-over");

      // Unlinked CLI-only project is NOT prematurely cached during periodic pass() before anyone
      // queries or links it (prevents stale BUILDING snapshot from an out-of-band CLI build).
      var cliDef = def.withName("cli-unlinked");
      Acting.as("ada", () -> new ProjectStore(fixture.db()).create(cliDef));
      box.hold(cliDef, "v1");
      envs.get().pass();
      assertEquals(
          null,
          new TemplateStore(fixture.db(), fixture.stores().streamLog(), clock)
              .find("cli-unlinked")
              .value()
              .orElseThrow()
              .templateCurrent(),
          "periodic pass skips unlinked never-queried CLI project");
      // Once queried via GET /v1/templates/{slug}, it becomes known and synced on pass().
      assertEquals(
          200, fixture.send("GET", "/v1/templates/cli-unlinked", ada.token(), null).statusCode());
      envs.get().pass();
      assertEquals(
          "v1",
          new TemplateStore(fixture.db(), fixture.stores().streamLog(), clock)
              .find("cli-unlinked")
              .value()
              .orElseThrow()
              .templateCurrent(),
          "once queried, periodic pass refreshes and syncs the named template");
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void aq1Aq3Aq6StandaloneProgressTemplateNamedRefusalsAndHiddenChannelsCount() throws Exception {
    var clock = Clock.fixed(AT, ZoneOffset.UTC);
    var box = new FakeTemplates(clock);
    var envs = new AtomicReference<Environments>();
    try (var fixture =
        MessagingServerFixture.start(
            clock,
            TurnWireGoldens.door(),
            stores -> {
              envs.set(
                  new Environments(
                      stores,
                      new EnvironmentTemplates(box.reader()),
                      new EnvironmentSizes(def -> List.of()),
                      box,
                      Runnable::run,
                      woken -> {}));
              return envs.get();
            })) {
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var secretCh = createChannel(fixture, ada, "ch-secret", "secret-ops");

      var created =
          fixture.send(
              "POST",
              "/v1/templates",
              ada.token(),
              Map.of(
                  "slug",
                  "standalone-box",
                  "name",
                  "Standalone Box",
                  "repositories",
                  List.of(Map.of("url", "https://example.com/standalone.git", "path", "repo")),
                  "computer",
                  Map.of("cpu", 2, "memory", "4GB", "disk", "20GB")));
      assertEquals(201, created.statusCode(), created.body());
      var standaloneDef =
          new ProjectStore(fixture.db()).findByName("standalone-box").orElseThrow().definition();
      box.hold(standaloneDef, null);
      envs.get().pass();

      var seqBeforeBuild = fixture.stores().streamLog().position();
      var buildRes = fixture.send("POST", "/v1/templates/standalone-box:build", ada.token(), null);
      assertEquals(202, buildRes.statusCode(), buildRes.body());
      envs.get().pass();
      var progressEvents =
          fixture
              .db()
              .query(
                  "SELECT payload FROM stream_events WHERE seq > ?1"
                      + " AND type = 'foundations.changed'",
                  row -> row.text(0),
                  seqBeforeBuild)
              .stream()
              .map(YamlUtil::parseMap)
              .map(m -> (Map<String, Object>) m.get("object"))
              .filter(o -> "template".equals(o.get("kind")) && "standalone-box".equals(o.get("id")))
              .count();
      assertTrue(progressEvents >= 1, "AQ1: standalone template build emits foundations.changed");

      var stalePut =
          fixture.send(
              "PUT",
              "/v1/templates/standalone-box",
              ada.token(),
              Map.of("computer", Map.of("cpu", 4, "memory", "8GB", "disk", "40GB")),
              "\"stale-etag\"");
      assertEquals(412, stalePut.statusCode(), stalePut.body());
      var staleMsg =
          ((Map<String, Object>) YamlUtil.parseMap(stalePut.body()).get("error"))
              .get("message")
              .toString();
      assertTrue(staleMsg.contains("standalone-box"), staleMsg);
      assertFalse(staleMsg.toLowerCase().contains("this channel"), staleMsg);

      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + secretCh + "/template",
                  ada.token(),
                  Map.of("template", "standalone-box"))
              .statusCode());
      var bobDetail =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/templates/standalone-box", bob.token(), null).body());
      assertEquals(List.of(), bobDetail.get("channels"));
      assertEquals(1, ((Number) bobDetail.get("other_channels_count")).intValue());

      var adaDetail =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/templates/standalone-box", ada.token(), null).body());
      assertEquals(1, ((List<?>) adaDetail.get("channels")).size());
      assertFalse(adaDetail.containsKey("other_channels_count"));

      var bobDelete = fixture.send("DELETE", "/v1/templates/standalone-box", bob.token(), null);
      assertEquals(409, bobDelete.statusCode(), bobDelete.body());
      var bobDeleteMsg =
          ((Map<String, Object>) YamlUtil.parseMap(bobDelete.body()).get("error"))
              .get("message")
              .toString();
      assertTrue(bobDeleteMsg.contains("1 channel you are not a member of"), bobDeleteMsg);
      assertFalse(bobDeleteMsg.contains("secret-ops"), bobDeleteMsg);
    }
  }

  private static String createChannel(
      MessagingServerFixture fixture,
      MessagingServerFixture.Caller caller,
      String clientId,
      String name)
      throws Exception {
    return YamlUtil.parseMap(
            fixture
                .send(
                    "POST",
                    "/v1/channels",
                    caller.token(),
                    Map.of("client_id", clientId, "name", name))
                .body())
        .get("id")
        .toString();
  }

  private static long countEnvironmentChanged(MessagingServerFixture fixture, String channelId) {
    return fixture
        .db()
        .queryOne(
            "SELECT COUNT(*) FROM stream_events"
                + " WHERE type = 'environment.changed' AND channel_id = ?1",
            row -> row.integer(0),
            channelId)
        .orElse(0L);
  }
}
