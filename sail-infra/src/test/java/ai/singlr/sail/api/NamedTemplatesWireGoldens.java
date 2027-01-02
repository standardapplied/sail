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

/**
 * Records first-class named sandbox template wire-next goldens ({@code /v1/templates*}, {@code PUT
 * /v1/channels/{channel}/template}, and {@code foundations.changed} for {@code kind: "template"})
 * for {@link WireGoldensTest}.
 */
final class NamedTemplatesWireGoldens {

  private static final Duration WAIT = Duration.ofSeconds(5);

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
}
