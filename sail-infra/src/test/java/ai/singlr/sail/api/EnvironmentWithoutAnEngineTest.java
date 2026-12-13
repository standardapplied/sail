/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;

import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.time.Duration;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Predicate;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * A channel set up on a box whose every Incus call fails (the VM's darwin server, which has no
 * container engine), through the box's own {@link Environments}, store and stream: the answer to
 * Set Up and a read right after it agree in everything but the template, which no request waits on
 * Incus to read; the template, read off the request, is told as unavailable by an event; and each
 * member's fresh read is then the event's object with their own {@code may}, which Set Up turned
 * over, so an app holding the Environment reads it again when an event tells it set up.
 */
class EnvironmentWithoutAnEngineTest {

  private static final Duration WAIT = Duration.ofSeconds(10);

  private MessagingServerFixture fixture;
  private MessagingServerFixture.Caller ada;
  private MessagingServerFixture.Caller bob;
  private String walk;

  @BeforeEach
  void setUp() throws Exception {
    var noEngine =
        new EnvironmentBox(
            definitions -> {
              throw new IOException("incus: command not found");
            },
            definition -> {
              throw new IOException("incus: command not found");
            },
            new TemplateMoves(),
            TemplateBox.NONE);
    fixture = MessagingServerFixture.start(stores -> Environments.onTheBox(stores, noEngine));
    ada = fixture.addPerson("ada", "Ada", "member");
    bob = fixture.addPerson("bob", "Bob", "member");
    walk =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels",
                        ada.token(),
                        Map.of("client_id", "ch-walk", "name", "walk"))
                    .body())
            .get("id")
            .toString();
    fixture.send("POST", "/v1/channels/" + walk + "/members", ada.token(), Map.of("id", bob.id()));
  }

  @AfterEach
  void tearDown() {
    fixture.close();
  }

  @Test
  void setUpIsAnsweredWithoutItsTemplateWhichAnEventTellsAndEveryReadThenMatches()
      throws Exception {
    var bobsBefore = read(bob);
    assertEquals(Map.of("change", false, "set_up", true, "template", false), bobsBefore.get("may"));

    try (var bobs = fixture.openStream("/v1/stream", bob.token())) {
      bobs.live(WAIT);
      var setUp =
          fixture.send(
              "PUT",
              environment(),
              ada.token(),
              Map.of(
                  "repositories",
                  List.of(),
                  "computer",
                  Map.of("cpu", 2, "memory", "4GB", "disk", "30GB")),
              read(ada).get("tag").toString());

      assertEquals(201, setUp.statusCode());
      var made = YamlUtil.parseMap(setUp.body());
      assertFalse(made.containsKey("template"), "Set Up waits on no read of Incus");
      assertEquals(
          withoutTemplate(made),
          withoutTemplate(read(ada)),
          "a read right after Set Up agrees with its answer but in the template");

      var told = toldWhere(bobs, object -> object.containsKey("template"));
      assertEquals(Map.of("state", "unavailable", "stale", false), told.get("template"));
      var bobsNow = read(bob);
      assertEquals(Map.of("change", true, "set_up", false, "template", false), bobsNow.get("may"));
      assertNotEquals(bobsBefore.get("may"), bobsNow.get("may"), "Set Up turns over Bob's may");
      assertEquals(told, withoutMay(bobsNow), "Bob's read is the event's object with his may");
      var adasNow = read(ada);
      assertEquals(withoutTemplate(made), withoutTemplate(adasNow));
      assertEquals(told, withoutMay(adasNow));
    }
  }

  @Test
  void aFirstSizeOnAnEnvironmentSetUpWithNoneIsAnsweredPendingThenToldWithoutIt() throws Exception {
    fixture.send(
        "PUT",
        environment(),
        ada.token(),
        Map.of("repositories", List.of()),
        read(ada).get("tag").toString());
    assertFalse(read(ada).containsKey("computer"), "set up with no size");

    try (var bobs = fixture.openStream("/v1/stream", bob.token())) {
      bobs.live(WAIT);
      var sized =
          fixture.send(
              "PUT",
              environment(),
              ada.token(),
              Map.of("computer", Map.of("cpu", 2, "memory", "4GB", "disk", "30GB")),
              read(ada).get("tag").toString());

      assertEquals(200, sized.statusCode());
      assertEquals(
          Map.of("cpu", 2, "memory", "4GB", "disk", "30GB", "pending", true),
          YamlUtil.parseMap(sized.body()).get("computer"));
      var told = toldWhere(bobs, object -> object.containsKey("computer") && !pending(object));
      assertEquals(Map.of("cpu", 2, "memory", "4GB", "disk", "30GB"), told.get("computer"));
      assertEquals(told, withoutMay(read(bob)));
    }
  }

  @Test
  void aNewSizeIsAnsweredPendingAndItsEndToldThoughNoWorkspaceCouldTakeIt() throws Exception {
    fixture.send(
        "PUT",
        environment(),
        ada.token(),
        Map.of(
            "repositories",
            List.of(),
            "computer",
            Map.of("cpu", 2, "memory", "4GB", "disk", "30GB")),
        read(ada).get("tag").toString());

    try (var bobs = fixture.openStream("/v1/stream", bob.token())) {
      bobs.live(WAIT);
      var sized =
          fixture.send(
              "PUT",
              environment(),
              ada.token(),
              Map.of("computer", Map.of("cpu", 4, "memory", "8GB", "disk", "50GB")),
              read(ada).get("tag").toString());

      assertEquals(200, sized.statusCode());
      assertEquals(
          Map.of("cpu", 4, "memory", "8GB", "disk", "50GB", "pending", true),
          YamlUtil.parseMap(sized.body()).get("computer"));
      var told = toldWhere(bobs, object -> object.containsKey("computer") && !pending(object));
      assertEquals(Map.of("cpu", 4, "memory", "8GB", "disk", "50GB"), told.get("computer"));
      assertEquals(told, withoutMay(read(bob)));
    }
  }

  private static boolean pending(Map<String, Object> object) {
    return object.get("computer") instanceof Map<?, ?> computer && computer.containsKey("pending");
  }

  /** The object of the first {@code environment.changed} on {@code stream} that {@code is}. */
  @SuppressWarnings("unchecked")
  private static Map<String, Object> toldWhere(
      MessagingServerFixture.SseStream stream, Predicate<Map<String, Object>> is)
      throws InterruptedException {
    while (true) {
      var frame = stream.nextFrame(WAIT);
      if (frame.eof()) {
        throw new AssertionError("the stream ended before the template was told");
      }
      if (frame.data() != null && "environment.changed".equals(frame.json().get("type"))) {
        var object = (Map<String, Object>) frame.json().get("object");
        if (is.test(object)) {
          return object;
        }
      }
    }
  }

  private Map<String, Object> read(MessagingServerFixture.Caller who) throws Exception {
    var response = fixture.send("GET", environment(), who.token(), null);
    assertEquals(200, response.statusCode());
    return YamlUtil.parseMap(response.body());
  }

  private String environment() {
    return "/v1/channels/" + walk + "/environment";
  }

  private static Map<String, Object> withoutTemplate(Map<String, Object> environment) {
    var copy = new HashMap<>(environment);
    copy.remove("template");
    return copy;
  }

  /** A read as an event tells it: without the reader's {@code may} and the answer's version. */
  private static Map<String, Object> withoutMay(Map<String, Object> environment) {
    var copy = new HashMap<>(environment);
    copy.remove("may");
    copy.remove("schema_version");
    return copy;
  }
}
