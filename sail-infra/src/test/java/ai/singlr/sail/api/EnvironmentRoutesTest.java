/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ProjectStore;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * {@code GET} and {@code PUT /v1/channels/{c}/environment} over HTTP: read by every member who has
 * not left (rule 28) and by a member scoped to other projects (rule 5), the channel's not found for
 * anyone else; changed under its tag by a member who may configure projects (rule 1), set up on a
 * channel with none (rule 3), each refusal in its own code and words; and a change told to the
 * channel's other members' devices.
 */
class EnvironmentRoutesTest {

  private static final Duration WAIT = Duration.ofSeconds(10);

  private MessagingServerFixture fixture;
  private MessagingServerFixture.Caller ada;
  private MessagingServerFixture.Caller bob;
  private MessagingServerFixture.Caller vic;
  private MessagingServerFixture.Caller sam;
  private String app;
  private String bare;

  @BeforeEach
  void setUp() throws Exception {
    fixture = MessagingServerFixture.start();
    ada = fixture.addPerson("ada", "Ada", "member");
    bob = fixture.addPerson("bob", "Bob", "member");
    vic = fixture.addPerson("vic", "Vic", "viewer");
    sam = fixture.addPerson("sam", "Sam", "member");
    fixture.fdes().restrict("bob");
    fixture.fdes().grant("bob", "elsewhere");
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
                        """)));
    app = channel("ch-app", "app");
    fixture.link(app, "app");
    bare = channel("ch-bare", "bare");
    for (var member : List.of(bob, vic)) {
      for (var channel : List.of(app, bare)) {
        fixture.send(
            "POST", "/v1/channels/" + channel + "/members", ada.token(), Map.of("id", member.id()));
      }
    }
  }

  @AfterEach
  void tearDown() {
    fixture.close();
  }

  @Test
  void everyMemberReadsItAScopedOneByMembershipAndAnyoneElseFindsNoChannel() throws Exception {
    var read = fixture.send("GET", environment(app), vic.token(), null);

    assertEquals(200, read.statusCode());
    assertTrue(read.headers().firstValue("Seq").isPresent());
    var body = YamlUtil.parseMap(read.body());
    assertEquals(true, body.get("set_up"));
    assertEquals(Map.of("cpu", 4, "memory", "8GB", "disk", "50GB"), body.get("computer"));
    assertEquals(Map.of("state", "unavailable", "stale", false), body.get("template"));
    assertEquals(200, fixture.send("GET", environment(app), bob.token(), null).statusCode());
    assertEquals(404, fixture.send("GET", environment(app), sam.token(), null).statusCode());
    assertEquals(
        "Unknown query parameter 'x'.",
        messageOf(fixture.send("GET", environment(app) + "?x=1", vic.token(), null)));
  }

  @Test
  void aChangeIsWrittenUnderItsTagAndToldToTheOtherMembersDevices() throws Exception {
    try (var bobs = fixture.openStream("/v1/stream", bob.token())) {
      bobs.live(WAIT);

      var changed =
          fixture.send(
              "PUT",
              environment(app),
              ada.token(),
              Map.of("computer", Map.of("cpu", 2, "memory", "4GB", "disk", "30GB")),
              tag(app));

      assertEquals(200, changed.statusCode());
      var body = YamlUtil.parseMap(changed.body());
      var frame = bobs.nextFrame(WAIT);
      assertEquals(changed.headers().firstValue("Seq").orElseThrow(), frame.id());
      assertEquals("environment.changed", frame.json().get("type"));
      assertEquals(app, frame.json().get("channel_id"));
      assertEquals(body.get("tag"), ((Map<?, ?>) frame.json().get("object")).get("tag"));
    }
  }

  @Test
  void aChannelWithNoEnvironmentIsSetUpOrLinkedToTheProjectOfItsNameByOneWhoMay() throws Exception {
    var setUp =
        fixture.send(
            "PUT",
            environment(bare),
            ada.token(),
            Map.of(
                "repositories",
                List.of(Map.of("url", "https://github.com/acme/bare.git", "path", "bare"))),
            tag(bare));

    assertEquals(201, setUp.statusCode());
    assertEquals(true, YamlUtil.parseMap(setUp.body()).get("set_up"));
    var other = channel("ch-other", "other");
    fixture.send("POST", "/v1/channels/" + other + "/members", ada.token(), Map.of("id", bob.id()));
    Acting.as("ada", () -> new ProjectStore(fixture.db()).upsert(TestDefinitions.named("other")));
    var notTheirs = fixture.send("PUT", environment(other), bob.token(), Map.of(), tag(other));
    assertEquals(403, notTheirs.statusCode());
    assertEquals(
        "A project named other already exists, and only someone who may configure it links this"
            + " channel to it.",
        messageOf(notTheirs));
    var linked = fixture.send("PUT", environment(other), ada.token(), Map.of(), tag(other));
    assertEquals(201, linked.statusCode(), "one who may configure the project links it");
  }

  @Test
  void eachRefusalOfAChangeIsSaidInItsOwnCodeAndWords() throws Exception {
    var tag = tag(app);
    var size =
        Map.<String, Object>of("computer", Map.of("cpu", 2, "memory", "4GB", "disk", "30GB"));

    var stale = fixture.send("PUT", environment(app), ada.token(), size, "not-the-tag");
    var notYours = fixture.send("PUT", environment(app), bob.token(), size, tag);
    var viewer = fixture.send("PUT", environment(app), vic.token(), size, tag);
    var stranger = fixture.send("PUT", environment(app), sam.token(), size, tag);
    var wrong =
        fixture.send(
            "PUT",
            environment(app),
            ada.token(),
            Map.of("computer", Map.of("cpu", 2, "memory", "lots", "disk", "30GB")),
            tag);
    var limit =
        fixture.send(
            "PUT",
            environment(app),
            ada.token(),
            Map.of("task_limit", Map.of("usd", 5, "seconds", 60)),
            tag);
    var untagged = fixture.send("PUT", environment(app), ada.token(), size);

    assertEquals(List.of(412, "precondition_failed"), codeOf(stale));
    assertEquals("The Environment changed since you read it.", messageOf(stale));
    assertEquals(List.of(403, "forbidden"), codeOf(notYours));
    assertEquals(
        "Only people who may configure projects change a channel's Environment.",
        messageOf(notYours));
    assertEquals(List.of(403, "read_only_credential"), codeOf(viewer));
    assertEquals(List.of(404, "not_found"), codeOf(stranger));
    assertEquals(List.of(422, "invalid_request"), codeOf(wrong));
    assertEquals(
        List.of("computer.memory"),
        errorOf(wrong).get("field_errors") instanceof List<?> fields
            ? fields.stream().map(field -> ((Map<?, ?>) field).get("field")).toList()
            : List.of());
    assertEquals("Unknown field 'task_limit'.", messageOf(limit));
    assertEquals(
        "If-Match is required: the tag of the Environment as you read it.", messageOf(untagged));
  }

  private String channel(String clientId, String name) throws Exception {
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

  private String tag(String channel) throws Exception {
    return YamlUtil.parseMap(fixture.send("GET", environment(channel), ada.token(), null).body())
        .get("tag")
        .toString();
  }

  private static String environment(String channel) {
    return "/v1/channels/" + channel + "/environment";
  }

  private static Map<?, ?> errorOf(HttpResponse<String> response) {
    return (Map<?, ?>) YamlUtil.parseMap(response.body()).get("error");
  }

  private static String messageOf(HttpResponse<String> response) {
    return errorOf(response).get("message").toString();
  }

  private static List<Object> codeOf(HttpResponse<String> response) {
    return List.of(response.statusCode(), errorOf(response).get("code"));
  }
}
