/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.TemplateBuild;
import java.net.http.HttpResponse;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

/**
 * The routes of a channel's template over HTTP (wire 4l, section 3): each verb answered at once,
 * {@code 202} with the Environment and the cursor its event is told at, {@code 200} when it began
 * nothing, and what the box then did told on the stream.
 */
class TemplateRoutesTest {

  private static final String AT = "2026-12-12T10:00:00.000Z";

  private TemplateHttp http;

  @AfterEach
  void tearDown() {
    http.close();
  }

  @Test
  void aBuildIsAnswered202BuildingAtItsEventsCursorThen200WhileItBuilds() throws Exception {
    http = new TemplateHttp(null, false);
    try (var stream = http.fixture.openStream("/v1/stream", http.bob.token())) {
      stream.live(TemplateHttp.WAIT);
      http.executor.hold();

      var asked = http.post(http.ada, ":build", null);

      assertEquals(202, asked.statusCode());
      var template = TemplateHttp.templateOf(asked);
      var build = (Map<?, ?>) template.get("build");
      assertEquals(
          List.of("building", http.ada.id(), AT, 0, TemplateBuild.STEPS, 7),
          List.of(
              template.get("state"),
              build.get("by"),
              build.get("started_at"),
              build.get("step"),
              build.get("steps"),
              ((List<?>) build.get("groups")).size()));
      assertEquals(
          Map.of("change", true, "set_up", false, "template", true),
          YamlUtil.parseMap(asked.body()).get("may"));
      var told = stream.nextFrame(TemplateHttp.WAIT);
      assertEquals(Optional.of(told.id()), asked.headers().firstValue("Seq"));
      assertEquals(template, templateOf(told));

      var again = http.post(http.erin, ":build", null);
      assertEquals(200, again.statusCode());
      assertEquals(template, TemplateHttp.templateOf(again));
      assertEquals(asked.headers().firstValue("Seq"), again.headers().firstValue("Seq"));

      http.executor.release();
      assertEquals(
          List.of(new FakeTemplates.Call("build", "app", "ada", List.of())), http.box.calls);
    }
  }

  @Test
  void anEditItsSaveItsDiscardAndATakeOverEachAnswer202ThenTheStreamSaysWhatTheBoxDid()
      throws Exception {
    http = new TemplateHttp("v1", false);
    try (var stream = http.fixture.openStream("/v1/stream", http.bob.token())) {
      stream.live(TemplateHttp.WAIT);
      http.executor.hold();

      var edit = http.post(http.ada, ":edit", null);
      assertEquals(202, edit.statusCode());
      assertEquals(editing(http.ada, "opening"), TemplateHttp.templateOf(edit).get("editing"));
      assertEquals(Optional.of(stream.nextFrame(TemplateHttp.WAIT).id()), seqOf(edit));
      var own = http.post(http.ada, ":edit", null);
      assertEquals(200, own.statusCode());
      assertEquals(seqOf(edit), seqOf(own));
      http.executor.release();
      assertEquals(editing(http.ada, "open"), editingTold(stream));

      http.executor.hold();
      var takeOver = http.post(http.erin, ":take-over", Map.of("from", http.ada.id()));
      assertEquals(202, takeOver.statusCode());
      var taking = new LinkedHashMap<>(editing(http.erin, "taking_over"));
      taking.put("from", http.ada.id());
      assertEquals(taking, TemplateHttp.templateOf(takeOver).get("editing"));
      assertEquals(Optional.of(stream.nextFrame(TemplateHttp.WAIT).id()), seqOf(takeOver));
      http.executor.release();
      assertEquals(editing(http.erin, "stopped"), editingTold(stream));

      http.executor.hold();
      var discard = http.post(http.erin, ":discard", null);
      assertEquals(202, discard.statusCode());
      assertEquals(
          editing(http.erin, "discarding"), TemplateHttp.templateOf(discard).get("editing"));
      assertEquals(Optional.of(stream.nextFrame(TemplateHttp.WAIT).id()), seqOf(discard));
      http.executor.release();
      assertEquals(null, editingTold(stream));

      http.opened(http.ada);
      stream.nextFrame(TemplateHttp.WAIT);
      stream.nextFrame(TemplateHttp.WAIT);
      http.executor.hold();
      var save = http.post(http.ada, ":save", Map.of("note", "  Added jq.  "));
      assertEquals(202, save.statusCode());
      assertEquals(editing(http.ada, "saving"), TemplateHttp.templateOf(save).get("editing"));
      assertEquals(Optional.of(stream.nextFrame(TemplateHttp.WAIT).id()), seqOf(save));
      http.executor.release();
      var saved = templateOf(stream.nextFrame(TemplateHttp.WAIT));
      assertEquals(
          List.of("v2", http.ada.id(), AT, "Added jq.", false),
          List.of(
              saved.get("version"),
              saved.get("saved_by"),
              saved.get("saved_at"),
              saved.get("note"),
              saved.containsKey("editing")));
    }
  }

  @Test
  void aVerbThatFailsIsToldFailedAndItsReasonReadOnlyByOneWhoBuildsAndEdits() throws Exception {
    http = new TemplateHttp("v1", false);
    http.box.failure = new IllegalArgumentException("The pool is full.");

    http.opened(http.ada);

    var shared = Map.of("verb", "edit", "by", http.ada.id(), "at", AT);
    var bobs = http.fixture.send("GET", environment(), http.bob.token(), null);
    assertEquals(shared, TemplateHttp.templateOf(bobs).get("failed"));
    assertFalse(TemplateHttp.templateOf(bobs).containsKey("editing"));
    var erins = http.fixture.send("GET", environment(), http.erin.token(), null);
    var own = new LinkedHashMap<String, Object>(shared);
    own.put("reason", "The pool is full.");
    assertEquals(own, TemplateHttp.templateOf(erins).get("failed"));
  }

  private String environment() {
    return "/v1/channels/" + http.channel + "/environment";
  }

  private static Optional<String> seqOf(HttpResponse<String> response) {
    return response.headers().firstValue("Seq");
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> templateOf(MessagingServerFixture.SseFrame frame) {
    assertEquals("environment.changed", frame.json().get("type"));
    var object = (Map<String, Object>) frame.json().get("object");
    return (Map<String, Object>) object.get("template");
  }

  /** The edit the next event on {@code stream} tells, null when it tells none. */
  private static Object editingTold(MessagingServerFixture.SseStream stream)
      throws InterruptedException {
    return templateOf(stream.nextFrame(TemplateHttp.WAIT)).get("editing");
  }

  private static Map<String, Object> editing(MessagingServerFixture.Caller by, String phase) {
    var editing = new LinkedHashMap<String, Object>();
    editing.put("by", by.id());
    editing.put("since", AT);
    editing.put("phase", phase);
    return editing;
  }

  /**
   * An editor removed from the channel no longer types in its template: the removal itself stops
   * the template, which ends every session in it, with no pass; the edit stays open, and the
   * channel is told it stopped.
   */
  @Test
  void removingAnEditorFromTheChannelStopsTheTemplateAtOnceAndItsEditStaysOpen() throws Exception {
    http = new TemplateHttp("v1", false);
    http.opened(http.erin);
    try (var stream = http.fixture.openStream("/v1/stream", http.bob.token())) {
      stream.live(TemplateHttp.WAIT);

      var removed =
          http.fixture.send(
              "DELETE",
              "/v1/channels/" + http.channel + "/members/" + http.erin.id(),
              http.ada.token(),
              null);
      http.executor.quiesce();

      assertEquals(204, removed.statusCode());
      assertEquals(
          new FakeTemplates.Call("rest", "app", "sail", List.of()), http.box.calls.getLast());
      var left = stream.nextFrame(TemplateHttp.WAIT);
      var told = stream.nextFrame(TemplateHttp.WAIT);
      assertEquals("member.changed", left.json().get("type"));
      assertEquals(
          Map.of("by", http.erin.id(), "since", AT, "phase", "stopped"),
          templateOf(told).get("editing"));
    }
  }
}
