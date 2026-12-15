/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ProjectStore;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Records a channel's Environment's HTTP and stream golden examples for {@link WireGoldensTest}
 * (V5a1): a member's read of one set up, its template saved by hand, and of one not set up; a
 * change of its repositories and the event it sends; repositories cloned to one folder, refused
 * under each; a change over a stale tag; a change by a member who may not configure the project,
 * though their scope lets them read it (rule 5); and the event a build's step sends. Then, of the
 * same channel, its template's verbs ({@link TemplateWireGoldens}), read from a recording box.
 * Last, once its project is renamed like the channel not set up, that channel's Set Up, refused: a
 * project is one channel's Environment.
 */
final class EnvironmentWireGoldens {

  private static final Instant SAVED = Instant.parse("2026-11-11T08:30:00Z");
  private static final Duration WAIT = Duration.ofSeconds(10);

  private EnvironmentWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var template = new AtomicReference<TemplateBuildService.Status>();
    var environments = new AtomicReference<Environments>();
    var box = new FakeTemplates(DateTimeUtils.clock);
    var onTheBox = new AtomicBoolean();
    try (var fixture =
        MessagingServerFixture.start(
            DateTimeUtils.clock,
            TurnWireGoldens.door(),
            stores -> {
              environments.set(
                  new Environments(
                      stores,
                      new EnvironmentTemplates(
                          definitions ->
                              onTheBox.get()
                                  ? box.reader().statuses(definitions)
                                  : Map.of("app", template.get())),
                      new EnvironmentSizes(definition -> List.of()),
                      box,
                      Runnable::run,
                      id -> {}));
              return environments.get();
            })) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "member");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");
      var carol =
          fixture.addPinnedPerson(
              "fde_00000000000000000000000000000009", "carol", "Carol", "member");
      fixture.fdes().restrict("carol");
      fixture.fdes().grant("carol", "elsewhere");
      Acting.as(
          "ada",
          () ->
              new ProjectStore(fixture.db())
                  .upsert(
                      TestDefinitions.yaml(
                          """
                          name: app
                          resources:
                            cpu: 4
                            memory: 8GB
                            disk: 50GB
                          repos:
                            - url: https://github.com/acme/app.git
                              path: app
                          agent:
                            type: claude-code
                            install: [claude-code, codex]
                          """)));
      var definition = new ProjectStore(fixture.db()).findByName("app").orElseThrow().definition();
      template.set(TemplateStatuses.ready(definition, "v3", "ada", SAVED));
      var app = channel(fixture, ada, "ch-env-app", "app");
      fixture.link(app, "app");
      var web = channel(fixture, ada, "ch-env-web", "web");
      for (var member : List.of(bob, carol)) {
        for (var channel : List.of(app, web)) {
          fixture.send(
              "POST",
              "/v1/channels/" + channel + "/members",
              ada.token(),
              Map.of("id", member.id()));
        }
      }
      var path = "/v1/channels/" + app + "/environment";
      environments.get().pass();

      var read = recorder.record(fixture::send, "environment", "GET", path, bob.token(), null);
      recorder.record(
          fixture::send,
          "environment-not-set-up",
          "GET",
          "/v1/channels/" + web + "/environment",
          bob.token(),
          null);
      var tag = read.get("tag").toString();
      assertEquals(
          app,
          YamlUtil.parseMap(fixture.send("GET", path, carol.token(), null).body())
              .get("channel_id"),
          "a member scoped to other projects reads it by membership");

      try (var live = fixture.openStream("/v1/stream", bob.token())) {
        live.live(WAIT);
        var change =
            Map.<String, Object>of(
                "repositories",
                List.of(
                    Map.of("url", "https://github.com/acme/app.git", "path", "app"),
                    Map.of("url", "https://github.com/acme/web.git", "path", "web")));
        recorder.record(
            (method, at, token, body) -> fixture.send(method, at, token, body, tag),
            "environment-put",
            "PUT",
            path,
            ada.token(),
            change);
        recorder.recordFrame("stream-environment-changed", changed(live));
        recorder.record(
            (method, at, token, body) -> fixture.send(method, at, token, body, tag),
            "refusal-environment-stale",
            "PUT",
            path,
            ada.token(),
            change);
        recorder.record(
            (method, at, token, body) ->
                fixture.send(method, at, token, body, readTag(fixture, path, ada.token())),
            "refusal-environment-invalid",
            "PUT",
            path,
            ada.token(),
            Map.of(
                "repositories",
                List.of(
                    Map.of("url", "https://github.com/acme/app.git", "path", "app"),
                    Map.of("url", "https://github.com/acme/web.git", "path", "app"))));
        recorder.record(
            (method, at, token, body) ->
                fixture.send(method, at, token, body, readTag(fixture, path, carol.token())),
            "refusal-environment-not-yours",
            "PUT",
            path,
            carol.token(),
            Map.of("repositories", List.of()));

        template.set(TemplateStatuses.building("app", "ada", 11, SAVED));
        environments.get().moved("app");
        var building = changed(live);
        recorder.recordFrame("stream-environment-changed-building", building);

        onTheBox.set(true);
        TemplateWireGoldens.record(
            new TemplateWireGoldens.Scene(
                recorder,
                fixture,
                live,
                Long.parseLong(building.id()),
                box,
                environments.get(),
                app,
                ada,
                bob));
      }
      Acting.as(
          "ada",
          () -> {
            var renamed = new ProjectStore(fixture.db());
            renamed.rename(
                "app", "web", renamed.findByName("app").orElseThrow().definition().withName("web"));
          });
      var webPath = "/v1/channels/" + web + "/environment";
      recorder.record(
          (method, at, token, body) ->
              fixture.send(method, at, token, body, readTag(fixture, webPath, ada.token())),
          "refusal-environment-set-up-held",
          "PUT",
          webPath,
          ada.token(),
          Map.of("repositories", List.of()));
    }
  }

  private static String channel(
      MessagingServerFixture fixture,
      MessagingServerFixture.Caller ada,
      String clientId,
      String name)
      throws Exception {
    return YamlUtil.parseMap(
            fixture
                .send(
                    "POST",
                    "/v1/channels",
                    ada.token(),
                    Map.of("client_id", clientId, "name", name))
                .body())
        .get("id")
        .toString();
  }

  private static String readTag(MessagingServerFixture fixture, String path, String token)
      throws Exception {
    return YamlUtil.parseMap(fixture.send("GET", path, token, null).body()).get("tag").toString();
  }

  private static MessagingServerFixture.SseFrame changed(MessagingServerFixture.SseStream live)
      throws Exception {
    var frame = live.nextFrame(WAIT);
    assertEquals("environment.changed", frame.json().get("type"), YamlUtil.dumpJson(frame.json()));
    return frame;
  }
}
