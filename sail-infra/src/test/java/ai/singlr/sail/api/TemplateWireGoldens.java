/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * Records the golden examples of a channel's template (V5a2, wire 4l) for {@link WireGoldensTest},
 * after {@link EnvironmentWireGoldens}' own and in its server: a build, an edit opened, its
 * terminal ticket, a save that fails, a take-over, a save and a discard, each verb's answer and the
 * event the box's work then sends, and each refusal a client words. The box is a recording one
 * ({@link FakeTemplates}) and its work runs on the request's thread, so every answer and every
 * event is the same on every run.
 */
final class TemplateWireGoldens {

  static final String ERIN_ID = "fde_00000000000000000000000000000003";
  static final String DAN_ID = "fde_00000000000000000000000000000004";

  /** The name a golden gives the session a ticket opens, which the server names at random. */
  private static final String SESSION = "app-0a1b2c3d";

  private static final Duration WAIT = Duration.ofSeconds(10);
  private static final Map<String, Object> NOTE = Map.of("note", "Added the linters.");

  /**
   * Where the examples are recorded: the server and its recorder, member Bob's live stream read up
   * to event {@code told}, the box whose templates the server reads from here on, and channel
   * {@code channel}, whose Environment is project {@code app}, made by {@code owner}.
   */
  record Scene(
      WireGoldensTest.Recorder recorder,
      MessagingServerFixture fixture,
      MessagingServerFixture.SseStream live,
      long told,
      FakeTemplates box,
      Environments environments,
      String channel,
      MessagingServerFixture.Caller owner,
      MessagingServerFixture.Caller member) {}

  private final Scene scene;
  private final String template;
  private long told;

  private TemplateWireGoldens(Scene scene) {
    this.scene = scene;
    this.template = "/v1/channels/" + scene.channel() + "/environment/template";
    this.told = scene.told();
  }

  static void record(Scene scene) throws Exception {
    new TemplateWireGoldens(scene).record();
  }

  private void record() throws Exception {
    var fixture = scene.fixture();
    var box = scene.box();
    var erin = fixture.addPinnedPerson(ERIN_ID, "erin", "Erin", "admin");
    var dan = fixture.addPinnedPerson(DAN_ID, "dan", "Dan", "admin");
    for (var admin : List.of(erin, dan)) {
      fixture.send(
          "POST",
          "/v1/channels/" + scene.channel() + "/members",
          scene.owner().token(),
          Map.of("id", admin.id()));
    }
    box.hold(fixture.stores().environments().definition("app").orElseThrow(), null);
    scene.environments().pass();
    assertEquals(List.of("missing"), told().stream().map(frame -> of(frame).get("state")).toList());

    post("refusal-template-not-admin", ":build", scene.member(), null);
    post("environment-template-build", ":build", erin, null);
    assertEquals(
        List.of("building"), told().stream().map(frame -> of(frame).get("state")).toList());
    box.built("app", "v1");
    scene.environments().moved("app");
    assertEquals(List.of("ready"), told().stream().map(frame -> of(frame).get("state")).toList());

    post("refusal-template-no-edit", "/terminal:ticket", erin, Map.of());
    post("environment-template-edit", ":edit", erin, null);
    frame("stream-environment-changed-editing", 1, List.of("opening", "open"));
    scene
        .recorder()
        .record(
            (method, path, token, body) -> {
              var answered = fixture.send(method, path, token, body);
              scene
                  .recorder()
                  .pinId(YamlUtil.parseMap(answered.body()).get("session").toString(), SESSION);
              return answered;
            },
            "environment-template-terminal-ticket",
            "POST",
            template + "/terminal:ticket",
            erin.token(),
            Map.of());
    post("refusal-template-someone-else", ":edit", dan, null);
    post("refusal-template-not-editor", ":save", dan, NOTE);
    post("refusal-template-invalid-note", ":save", erin, Map.of("note", "— · —"));

    box.failure = new IllegalStateException("The pool is full.");
    fixture.send("POST", template + ":save", erin.token(), NOTE);
    var failed = frame("stream-environment-changed-save-failed", 1, List.of("saving", "open"));
    assertEquals(
        Map.of("verb", "save", "by", ERIN_ID, "at", DateTimeUtils.format(DateTimeUtils.now())),
        of(failed).get("failed"),
        "an event says a verb failed, never why");
    box.failure = null;

    post("environment-template-take-over", ":take-over", dan, Map.of("from", erin.id()));
    frame("stream-environment-changed-taken-over", 0, List.of("taking_over", "stopped"));
    post("environment-template-save", ":save", dan, NOTE);
    frame("stream-environment-changed-saving", 0, List.of("saving", "none"));

    fixture.send("POST", template + ":edit", dan.token(), null);
    told();
    post("environment-template-discard", ":discard", dan, null);
    assertEquals(
        List.of("discarding", "none"), told().stream().map(TemplateWireGoldens::phase).toList());

    recordCurrentMoved(erin, dan);
  }

  /**
   * Rule 16 from the thread: Erin's thread's computer, cloned from the current version, is told the
   * version a save of Dan's then makes current, in a {@code computer.changed} after the channel's
   * {@code environment.changed}, so a thread that holds no Environment says "v2 · v3 is current".
   */
  private void recordCurrentMoved(
      MessagingServerFixture.Caller erin, MessagingServerFixture.Caller dan) throws Exception {
    var fixture = scene.fixture();
    var thread =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels/" + scene.channel() + "/threads",
                        erin.token(),
                        Map.of(
                            "client_id",
                            "th-template-current",
                            "title",
                            "Lint the app",
                            "text",
                            "Let's begin.",
                            "visibility",
                            "channel"))
                    .body())
            .get("id")
            .toString();
    var computers = fixture.stores().computers();
    var begun = computers.begin(erin.id(), thread, List.of("t-current"), 4, true).value();
    computers.ran(thread, begun.attempt(), "v2");
    fixture.send("POST", template + ":edit", dan.token(), null);
    told();
    fixture.send("POST", template + ":save", dan.token(), NOTE);
    var frames = new ArrayList<MessagingServerFixture.SseFrame>();
    var upTo = fixture.stores().streamLog().position();
    while (told < upTo) {
      var frame = scene.live().nextFrame(WAIT);
      told = Long.parseLong(frame.id());
      frames.add(frame);
    }
    assertEquals(
        List.of("environment.changed", "environment.changed", "computer.changed"),
        frames.stream().map(frame -> frame.json().get("type")).toList(),
        "saving, saved, then the computer the save left behind");
    var moved = frames.getLast();
    assertEquals(
        List.of("v2", "v3"),
        List.of(
            ((Map<?, ?>) moved.json().get("object")).get("template_version"),
            ((Map<?, ?>) moved.json().get("object")).get("template_current")));
    scene.recorder().recordFrame("stream-computer-changed-template-current", moved);
  }

  private void post(
      String name, String verb, MessagingServerFixture.Caller who, Map<String, Object> body)
      throws Exception {
    scene
        .recorder()
        .record(scene.fixture()::send, name, "POST", template + verb, who.token(), body);
  }

  /**
   * Records as {@code name} the {@code index}-th of the events the last request sent, which tell
   * the edit in {@code phases}, in order.
   */
  private MessagingServerFixture.SseFrame frame(String name, int index, List<String> phases)
      throws Exception {
    var frames = told();
    assertEquals(phases, frames.stream().map(TemplateWireGoldens::phase).toList(), name);
    scene.recorder().recordFrame(name, frames.get(index));
    return frames.get(index);
  }

  /** Every {@code environment.changed} sent since this was last asked, in order. */
  private List<MessagingServerFixture.SseFrame> told() throws Exception {
    var upTo = scene.fixture().stores().streamLog().position();
    var frames = new ArrayList<MessagingServerFixture.SseFrame>();
    while (told < upTo) {
      var frame = scene.live().nextFrame(WAIT);
      told = Long.parseLong(frame.id());
      if ("environment.changed".equals(frame.json().get("type"))) {
        frames.add(frame);
      }
    }
    return frames;
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> of(MessagingServerFixture.SseFrame frame) {
    var object = (Map<String, Object>) frame.json().get("object");
    return (Map<String, Object>) object.get("template");
  }

  /** The phase of the edit {@code frame} tells, {@code none} when it tells no edit. */
  private static String phase(MessagingServerFixture.SseFrame frame) {
    return of(frame).get("editing") instanceof Map<?, ?> editing
        ? editing.get("phase").toString()
        : "none";
  }
}
