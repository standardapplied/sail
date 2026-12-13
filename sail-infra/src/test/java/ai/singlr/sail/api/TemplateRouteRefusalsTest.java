/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.config.YamlUtil;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

/**
 * What the routes of a channel's template refuse, in the order and the words of wire 4l: a
 * read-only credential, a request that is not the verb's, anyone who is no member, a member who is
 * no admin, a channel with no Environment, a template not read yet, then each verb's own.
 */
class TemplateRouteRefusalsTest {

  private static final List<String> VERBS =
      List.of(":build", ":edit", ":save", ":discard", ":take-over", "/terminal:ticket");
  private static final String NOT_AN_ADMINS =
      "Only an admin who is a member of this channel builds and edits its template.";

  private TemplateHttp http;

  @AfterEach
  void tearDown() {
    http.close();
  }

  @Test
  void aReadOnlyCredentialIsRefusedEveryVerbBeforeItsRequestIsRead() throws Exception {
    http = new TemplateHttp("v1", true);

    for (var verb : VERBS) {
      assertEquals(
          List.of(403, "read_only_credential", "This credential is read-only."),
          TemplateHttp.refusal(http.post(http.vic, verb + "?x=1", Map.of("nope", 1))),
          verb);
    }
  }

  @Test
  void aQueryAnUnknownFieldAndABodyWhereNoneIsTakenAreRefused422() throws Exception {
    http = new TemplateHttp("v1", true);

    for (var verb : VERBS) {
      assertEquals(
          List.of(422, "invalid_request", "Unknown query parameter 'x'."),
          TemplateHttp.refusal(http.post(http.ada, verb + "?x=1", valid(verb))),
          verb);
      var extra = new LinkedHashMap<String, Object>();
      if (valid(verb) != null) {
        extra.putAll(valid(verb));
      }
      extra.put("nope", 1);
      assertEquals(
          List.of(422, "invalid_request", "Unknown field 'nope'."),
          TemplateHttp.refusal(http.post(http.ada, verb, extra)),
          verb);
    }
    assertEquals(
        List.of(422, "invalid_request", "from is required."),
        TemplateHttp.refusal(http.post(http.erin, ":take-over", Map.of())));
    assertEquals(
        List.of(422, "invalid_request", "from must be a string."),
        TemplateHttp.refusal(http.post(http.erin, ":take-over", Map.of("from", 7))));
    assertEquals(
        List.of(422, "invalid_request", "open must be true or false."),
        TemplateHttp.refusal(http.post(http.ada, "/terminal:ticket", Map.of("open", "yes"))));
    assertEquals(List.of(), http.box.calls);
  }

  @Test
  void aSavesNoteIsRefusedUnderItsFieldInTheEnginesWords() throws Exception {
    http = new TemplateHttp("v1", true);
    http.opened(http.ada);
    var refused = new LinkedHashMap<Map<String, Object>, String>();
    refused.put(Map.of(), "A note describing what changed is required.");
    refused.put(
        Map.of("note", "   "), "A note describing what changed is required (1 to 200 characters).");
    refused.put(
        Map.of("note", "two\nlines"),
        "The note cannot contain control characters such as newlines or tabs.");
    refused.put(
        Map.of("note", "x".repeat(201)), "The note is 201 characters, and must be at most 200.");
    refused.put(Map.of("note", "..."), "The note must include at least one letter or digit.");

    for (var each : refused.entrySet()) {
      var response = http.post(http.ada, ":save", each.getKey());

      assertEquals(
          List.of(422, "invalid_request", each.getValue()), TemplateHttp.refusal(response));
      assertEquals(
          List.of(Map.of("field", "note", "message", each.getValue())),
          ((Map<?, ?>) YamlUtil.parseMap(response.body()).get("error")).get("field_errors"));
    }
    assertEquals(List.of("open"), http.box.verbs());
  }

  @Test
  void anyoneWhoIsNoMemberGetsTheChannels404AndAMemberWhoIsNoAdminIsRefusedInWords()
      throws Exception {
    http = new TemplateHttp("v1", true);
    var bare = http.channelOf("bare");

    for (var verb : VERBS) {
      assertEquals(
          List.of(404, "not_found", "Channel not found."),
          TemplateHttp.refusal(http.post(http.dan, verb, valid(verb))),
          verb);
      assertEquals(
          List.of(404, "not_found", "Channel not found."),
          TemplateHttp.refusal(
              http.fixture.send(
                  "POST", TemplateHttp.path("no-such", verb), http.ada.token(), valid(verb))),
          verb);
      assertEquals(
          List.of(403, "forbidden", NOT_AN_ADMINS),
          TemplateHttp.refusal(http.post(http.bob, verb, valid(verb))),
          verb);
      assertEquals(
          List.of(403, "forbidden", NOT_AN_ADMINS),
          TemplateHttp.refusal(
              http.fixture.send(
                  "POST", TemplateHttp.path(bare, verb), http.bob.token(), valid(verb))),
          "no admin is said before no Environment: " + verb);
      assertEquals(
          List.of(409, "conflict", "This channel has no Environment yet."),
          TemplateHttp.refusal(
              http.fixture.send(
                  "POST", TemplateHttp.path(bare, verb), http.ada.token(), valid(verb))),
          verb);
    }
    assertEquals(List.of(), http.box.calls);
  }

  @Test
  void eachVerbsOwnRefusalsAreSaidWordForWord() throws Exception {
    http = new TemplateHttp("v1", true);
    var none = "This channel's template has no edit open.";

    assertEquals(
        List.of(
            409,
            "conflict",
            "This channel's template is built from the Environment as it is: there is nothing to"
                + " build."),
        refusal(http.ada, ":build"));
    assertEquals(List.of(409, "conflict", none), refusal(http.ada, ":save"));
    assertEquals(List.of(409, "conflict", none), refusal(http.ada, ":discard"));
    assertEquals(List.of(409, "conflict", none), refusal(http.erin, ":take-over"));

    http.executor.hold();
    http.post(http.ada, ":edit", null);
    for (var verb : List.of(":save", ":discard")) {
      assertEquals(
          List.of(409, "conflict", "This edit is being opened."), refusal(http.ada, verb), verb);
    }
    assertEquals(
        List.of(409, "conflict", "This edit is being opened."), refusal(http.erin, ":take-over"));
    http.executor.release();

    assertEquals(
        List.of(
            409,
            "conflict",
            "This channel's template is being edited: it is built once the edit is saved or"
                + " discarded."),
        refusal(http.erin, ":build"));
    assertEquals(
        List.of(
            409,
            "conflict",
            "Someone else is editing this channel's template: take it over to edit it."),
        refusal(http.erin, ":edit"));
    for (var verb : List.of(":save", ":discard")) {
      assertEquals(
          List.of(
              403,
              "forbidden",
              "Only the person who opened this edit saves or discards it: take it over first."),
          refusal(http.erin, verb),
          verb);
    }
    assertEquals(
        List.of(409, "conflict", "You hold this edit already."),
        TemplateHttp.refusal(http.post(http.ada, ":take-over", Map.of("from", http.ada.id()))));
    assertEquals(
        List.of(
            409,
            "conflict",
            "This edit changed hands since you read it: read the Environment again."),
        TemplateHttp.refusal(http.post(http.erin, ":take-over", Map.of("from", http.bob.id()))));
    assertEquals(List.of("open"), http.box.verbs(), "a refused verb asks nothing of the box");
  }

  @Test
  void anEditIsRefusedOfATemplateWithNoVersionAndOfOneBeingBuilt() throws Exception {
    http = new TemplateHttp(null, true);

    assertEquals(
        List.of(409, "conflict", "This channel's template has no version yet: build it first."),
        refusal(http.ada, ":edit"));
    http.executor.hold();
    assertEquals(202, http.post(http.ada, ":build", null).statusCode());
    assertEquals(
        List.of(
            409,
            "conflict",
            "This channel's template is being built: edit it once the build ends."),
        refusal(http.ada, ":edit"));
    http.executor.release();
  }

  @Test
  void aTemplateNotReadYetIsSaidSoAndAServerWithNoEngineBuildsNone() throws Exception {
    http = new TemplateHttp("v1", true);
    var web = http.channelOf("web");
    http.fixture.addProject("web", List.of("claude-code"));
    http.fixture.link(web, "web");
    http.executor.hold();

    for (var verb : VERBS.subList(0, 5)) {
      assertEquals(
          List.of(
              409,
              "conflict",
              "Sail has not read this channel's template yet: ask again in a moment."),
          TemplateHttp.refusal(
              http.fixture.send(
                  "POST", TemplateHttp.path(web, verb), http.ada.token(), valid(verb))),
          verb);
    }
    http.executor.release();
    http.close();

    try (var plain = MessagingServerFixture.start()) {
      var ada = plain.addPerson("ada", "Ada", "admin");
      plain.addProject("app", List.of("claude-code"));
      var app = plain.stores().channels().createChannel(ada.id(), "c-app", "app").value().id();
      plain.link(app, "app");
      for (var verb : VERBS.subList(0, 5)) {
        assertEquals(
            List.of(
                500,
                "container_error",
                "This server has no container engine, so it builds no templates."),
            TemplateHttp.refusal(
                plain.send("POST", TemplateHttp.path(app, verb), ada.token(), valid(verb))),
            verb);
      }
    }
  }

  /** {@code who}'s refusal of {@code verb}, asked as the verb is. */
  private List<Object> refusal(MessagingServerFixture.Caller who, String verb) throws Exception {
    return TemplateHttp.refusal(http.post(who, verb, valid(verb)));
  }

  /** A body {@code verb} takes, null for a verb that takes none. */
  private Map<String, Object> valid(String verb) {
    return switch (verb) {
      case ":save" -> Map.of("note", "Added jq.");
      case ":take-over" -> Map.of("from", http.ada.id());
      default -> null;
    };
  }
}
