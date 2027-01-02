/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Records first-class named sandbox template goldens ({@code /v1/templates*}, {@code PUT
 * /v1/channels/{channel}/template}, and {@code foundations.changed} for {@code kind: "template"})
 * for {@link WireGoldensTest}. Promoted examples stay in {@code wire/}; new lifecycle and refusal
 * examples land in {@code wire-next/}.
 */
final class NamedTemplatesWireGoldens {

  private static final Duration WAIT = Duration.ofSeconds(5);
  private static final String ERIN_ID = "fde_00000000000000000000000000000003";
  private static final String DAN_ID = "fde_00000000000000000000000000000004";
  private static final String SESSION = "backend-0a1b2c3d";

  private NamedTemplatesWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaPin) throws Exception {
    try (var fixture =
        MessagingServerFixture.start(
            DateTimeUtils.clock, SailApiServer.PrivateNetwork.NONE, Environments::withoutEngine)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var channel =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-tpl-eng", "name", "engineering"))
                      .body())
              .get("id")
              .toString();

      try (var live = fixture.openStream("/v1/stream", ada.token())) {
        live.live(WAIT);
        recorder.record(
            fixture::send,
            "template-created",
            "POST",
            "/v1/templates",
            ada.token(),
            Map.of(
                "slug",
                "backend",
                "name",
                "Backend Services",
                "description",
                "Shared Java + Postgres engineering environment.",
                "repositories",
                List.of(Map.of("url", "https://github.com/acme/backend.git", "path", "backend")),
                "computer",
                Map.of("cpu", 4, "memory", "8GB", "disk", "50GB")));
        var frame = live.nextOfType("foundations.changed", WAIT);
        assertEquals("template", ((Map<?, ?>) frame.json().get("object")).get("kind"));
        recorder.recordFrame("stream-foundations-changed-template", frame);
      }

      recorder.record(fixture::send, "templates", "GET", "/v1/templates", ada.token(), null);

      recorder.record(
          fixture::send, "template-detail", "GET", "/v1/templates/backend", ada.token(), null);

      recorder.record(
          fixture::send,
          "channel-template-assigned",
          "PUT",
          "/v1/channels/" + channel + "/template",
          ada.token(),
          Map.of("template", "backend"));

      var detachBody = new LinkedHashMap<String, Object>();
      detachBody.put("template", null);
      recorder.record(
          fixture::send,
          "channel-template-detached",
          "PUT",
          "/v1/channels/" + channel + "/template",
          ada.token(),
          detachBody);
    }
  }

  static void recordLifecycleAndRefusals(WireGoldensTest.Recorder recorder, String adaPin)
      throws Exception {
    var box = new FakeTemplates(DateTimeUtils.clock);
    var envs = new AtomicReference<Environments>();
    try (var fixture =
        MessagingServerFixture.start(
            DateTimeUtils.clock,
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
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var erin = fixture.addPinnedPerson(ERIN_ID, "erin", "Erin", "admin");
      var dan = fixture.addPinnedPerson(DAN_ID, "dan", "Dan", "admin");

      var created =
          fixture.send(
              "POST",
              "/v1/templates",
              ada.token(),
              Map.of(
                  "slug",
                  "backend",
                  "name",
                  "Backend Services",
                  "description",
                  "Shared Java + Postgres engineering environment.",
                  "repositories",
                  List.of(Map.of("url", "https://github.com/acme/backend.git", "path", "backend")),
                  "computer",
                  Map.of("cpu", 4, "memory", "8GB", "disk", "50GB")));
      assertEquals(201, created.statusCode(), created.body());
      var tag = YamlUtil.parseMap(created.body()).get("tag").toString();

      recorder.record(
          fixture::send,
          "refusal-template-slug-taken",
          "POST",
          "/v1/templates",
          ada.token(),
          Map.of("slug", "backend", "name", "Duplicate Backend"));

      recorder.record(
          fixture::send,
          "refusal-template-if-match-required",
          "PUT",
          "/v1/templates/backend",
          ada.token(),
          Map.of("computer", Map.of("cpu", 8, "memory", "16GB", "disk", "100GB")));

      recorder.record(
          (method, path, token, body) ->
              fixture.send(method, path, token, body, "\"stale00000000\""),
          "refusal-template-stale",
          "PUT",
          "/v1/templates/backend",
          ada.token(),
          Map.of("computer", Map.of("cpu", 8, "memory", "16GB", "disk", "100GB")));

      recorder.record(
          (method, path, token, body) -> fixture.send(method, path, token, body, "\"" + tag + "\""),
          "template-updated",
          "PUT",
          "/v1/templates/backend",
          ada.token(),
          Map.of(
              "name",
              "Core Backend",
              "description",
              "Updated Java + Postgres engineering environment.",
              "computer",
              Map.of("cpu", 8, "memory", "16GB", "disk", "100GB"),
              "is_default",
              true));

      recorder.record(
          fixture::send,
          "refusal-template-unset-default",
          "PUT",
          "/v1/templates/backend",
          ada.token(),
          Map.of("is_default", false));

      recorder.record(
          fixture::send,
          "refusal-template-delete-default",
          "DELETE",
          "/v1/templates/backend",
          ada.token(),
          null);

      var second =
          fixture.send(
              "POST",
              "/v1/templates",
              ada.token(),
              Map.of(
                  "slug",
                  "worker",
                  "name",
                  "Worker Pool",
                  "computer",
                  Map.of("cpu", 2, "memory", "4GB", "disk", "25GB")));
      assertEquals(201, second.statusCode(), second.body());

      var privateChannel =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-tpl-priv", "name", "secret-ops"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + privateChannel + "/template",
                  ada.token(),
                  Map.of("template", "worker"))
              .statusCode());

      recorder.record(
          fixture::send,
          "template-detail-hidden-channels",
          "GET",
          "/v1/templates/worker",
          erin.token(),
          null);

      recorder.record(
          fixture::send,
          "refusal-template-delete-assigned",
          "DELETE",
          "/v1/templates/worker",
          erin.token(),
          null);

      var detach = new LinkedHashMap<String, Object>();
      detach.put("template", null);
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/channels/" + privateChannel + "/template", ada.token(), detach)
              .statusCode());
      recorder.record(
          fixture::send, "template-deleted", "DELETE", "/v1/templates/worker", ada.token(), null);

      box.hold(fixture.stores().environments().definition("backend").orElseThrow(), null);
      envs.get().pass();

      recorder.record(
          fixture::send,
          "template-build",
          "POST",
          "/v1/templates/backend:build",
          erin.token(),
          null);
      box.built("backend", "v1");
      envs.get().moved("backend");

      recorder.record(
          fixture::send, "template-edit", "POST", "/v1/templates/backend:edit", erin.token(), null);

      recorder.record(
          (method, path, token, body) -> {
            var answered = fixture.send(method, path, token, body);
            recorder.pinId(YamlUtil.parseMap(answered.body()).get("session").toString(), SESSION);
            return answered;
          },
          "template-terminal-ticket",
          "POST",
          "/v1/templates/backend/terminal:ticket",
          erin.token(),
          Map.of());

      recorder.record(
          fixture::send,
          "template-take-over",
          "POST",
          "/v1/templates/backend:take-over",
          dan.token(),
          Map.of("from", erin.id()));

      recorder.record(
          fixture::send,
          "template-save",
          "POST",
          "/v1/templates/backend:save",
          dan.token(),
          Map.of("note", "Installed build tools."));

      assertEquals(
          202, fixture.send("POST", "/v1/templates/backend:edit", dan.token(), null).statusCode());
      recorder.record(
          fixture::send,
          "template-discard",
          "POST",
          "/v1/templates/backend:discard",
          dan.token(),
          null);
    }
  }
}
