/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.EnvironmentStore.State;
import ai.singlr.sail.store.TemplateEdits.Ask;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Supplier;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * A channel's template verbs as a request asks them (V5a2): who builds and edits (rule 2), the
 * order they are refused in, what each writes and tells in its one transaction, and what a reader
 * is shown of the edit and of the last verb that failed.
 */
class EnvironmentTemplateTest extends EnvironmentWorld {

  private static final Instant LATER = AT.plus(Duration.ofMinutes(5));
  private static final String NOT_AN_ADMINS =
      "Only an admin who is a member of this channel builds and edits its template.";

  private EnvironmentTemplate template;
  private String erin;
  private String finn;

  @BeforeEach
  void setUp() {
    template = new EnvironmentTemplate(environments, clock::get);
    erin = fdes.add("erin", "Erin", "erin@example.com", "admin").id();
    finn = fdes.add("finn", "Finn", "finn@example.com", "admin").id();
    for (var channel : List.of(app, bare)) {
      channels.addMember(ada, channel, erin);
    }
    channels.addMember(ada, app, finn);
    facts.template = FakeFacts.template(State.READY, "v4", false, true);
  }

  @Test
  void onlyAnAdminBuildsAndEditsAndAnyOtherMemberIsRefusedInWords() {
    var refused =
        Map.of(
            member("ada"), ada,
            person("bob", Role.VIEWER), bob,
            member("carol").withScope(ProjectScope.of(List.of("elsewhere"))), carol);
    var events = ChannelStoreTest.eventCount(db);

    refused.forEach(
        (actor, id) -> {
          for (var verb : verbs(id, app)) {
            assertEquals(
                NOT_AN_ADMINS,
                assertThrows(MessagingRefusedException.class, () -> Acting.by(actor, verb::get))
                    .getMessage(),
                actor.handle());
          }
          assertEquals(
              NOT_AN_ADMINS,
              assertThrows(
                      MessagingRefusedException.class,
                      () -> Acting.by(actor, () -> template.build(id, bare, facts)))
                  .getMessage(),
              "refused as no admin before the channel is said to have no Environment");
        });

    assertEquals(events, ChannelStoreTest.eventCount(db));
    assertEquals(List.of(), facts.asked);
    assertEquals(List.of(), template.edits().all());
  }

  @Test
  void anAdminWhoIsNoMemberOrLeftGetsTheChannelsNotFound() {
    var gia = fdes.add("gia", "Gia", "gia@example.com", "admin").id();
    channels.removeMember(finn, app, finn);

    for (var outsider : Map.of("gia", gia, "finn", finn).entrySet()) {
      for (var verb : verbs(outsider.getValue(), app)) {
        assertEquals(
            "Channel not found.",
            assertThrows(
                    MessagingNotFoundException.class,
                    () -> Acting.by(admin(outsider.getKey()), verb::get))
                .getMessage());
      }
    }
  }

  @Test
  void aVerbIsRefusedWhileTheChannelIsNotSetUpThenUnreadThenWithNoEngine() {
    facts.template = null;
    for (var verb : verbs(erin, bare)) {
      assertEquals("This channel has no Environment yet.", conflict("erin", verb));
    }
    for (var verb : asks(erin, app)) {
      assertEquals(
          "Sail has not read this channel's template yet: ask again in a moment.",
          conflict("erin", verb));
    }
    facts.template = EnvironmentStore.Template.unavailable();
    for (var verb : asks(erin, app)) {
      assertEquals(
          "This server has no container engine, so it builds no templates.",
          assertThrows(EnvironmentStore.NoEngine.class, () -> Acting.by(admin("erin"), verb::get))
              .getMessage());
    }
    assertEquals(List.of(), facts.asked);
  }

  @Test
  void aBuildSaysBuildingFromNowTellsTheChannelOnceAndAnswersAtItsCursor() {
    facts.template = FakeFacts.template(State.MISSING, null, false, false);
    facts.failure = new EnvironmentStore.Failure("edit", erin, SAVED, "It broke.", null);
    var events = ChannelStoreTest.eventCount(db);

    var asked = Acting.by(admin("erin"), () -> template.build(erin, app, facts));

    assertTrue(asked.began());
    assertEquals("app", asked.project());
    assertEquals(List.of(new FakeFacts.Asked("app", "erin", AT)), facts.asked);
    var build = new LinkedHashMap<String, Object>();
    build.put("by", erin);
    build.put("started_at", "2026-12-12T10:00:00.000Z");
    build.put("step", 0);
    build.put("steps", 2);
    build.put("step_names", List.of("a", "b"));
    build.put("groups", List.of(Map.of("name", "container_created", "first_step", 1)));
    assertEquals(
        Map.of("state", "building", "stale", false, "build", build),
        asked.environment().get("template"));
    assertEquals(
        Map.of("change", true, "set_up", false, "template", true), asked.environment().get("may"));
    assertEquals(events + 1, ChannelStoreTest.eventCount(db));
    var event = ChannelStoreTest.readEvents(db).getLast();
    assertEquals("environment.changed", event.get("type"));
    assertEquals(app, event.get("channel_id"));
    assertEquals(asked.seq(), ((Number) event.get("seq")).longValue());
    assertEquals(asked.seq(), log.position());
    var told = lastTold();
    assertFalse(told.containsKey("may"), "what a reader may do is never told to the channel");
    assertEquals("building", ((Map<?, ?>) told.get("template")).get("state"));
  }

  @Test
  void aBuildAskedWhileItBuildsBeginsNothingAndTellsNothing() {
    open(erin);
    facts.template = FakeFacts.template(State.BUILDING, "v4", true, true);
    var events = ChannelStoreTest.eventCount(db);

    var asked = Acting.by(admin("finn"), () -> template.build(finn, app, facts));

    assertFalse(asked.began());
    assertEquals(log.position(), asked.seq());
    assertEquals("building", ((Map<?, ?>) asked.environment().get("template")).get("state"));
    assertEquals(events, ChannelStoreTest.eventCount(db));
    assertEquals(1, facts.asked.size(), "only the edit opened before was asked of the box");
  }

  @Test
  void aBuildIsRefusedWhileEditedThenWithNoSizeThenWithNothingToBuild() {
    Acting.by(
        admin("erin"),
        () ->
            environments.change(
                erin,
                bare,
                new EnvironmentStore.Change(List.of(), null, EnvironmentObjects.tagOf(null)),
                facts));
    assertEquals(
        "This channel's Environment sets no size, and a template is built at one: set its CPU,"
            + " memory and disk first.",
        conflict("erin", () -> template.build(erin, bare, facts)));
    assertEquals(
        "This channel's template is built from the Environment as it is: there is nothing to"
            + " build.",
        conflict("erin", () -> template.build(erin, app, facts)));
    open(erin);
    assertEquals(
        "This channel's template is being edited: it is built once the edit is saved or"
            + " discarded.",
        conflict("finn", () -> template.build(finn, app, facts)));
    Acting.by(admin("erin"), () -> template.edit(erin, bare, new Ask.Open(), facts));
    assertEquals(
        "This channel's template is being edited: it is built once the edit is saved or"
            + " discarded.",
        conflict("erin", () -> template.build(erin, bare, facts)),
        "an edit open is said before a size that is missing");
    assertEquals(2, facts.asked.size(), "the two edits opened, and no build");
  }

  @Test
  void aStaleOrFailedTemplateIsBuilt() {
    for (var buildable :
        List.of(
            FakeFacts.template(State.READY, "v4", true, false),
            FakeFacts.template(State.FAILED, null, false, false))) {
      facts.template = buildable;

      assertTrue(Acting.by(admin("erin"), () -> template.build(erin, app, facts)).began());
    }
  }

  @Test
  void anEditIsOpenedOnlyOfATemplateWithAVersionThatIsNotBeingBuilt() {
    facts.template = FakeFacts.template(State.BUILDING, "v4", false, true);
    assertEquals(
        "This channel's template is being built: edit it once the build ends.",
        conflict("erin", () -> template.edit(erin, app, new Ask.Open(), facts)));
    facts.template = FakeFacts.template(State.BUILDING, null, false, true);
    assertEquals(
        "This channel's template is being built: edit it once the build ends.",
        conflict("erin", () -> template.edit(erin, app, new Ask.Open(), facts)),
        "a build under way is said before a version that is missing");
    facts.template = FakeFacts.template(State.MISSING, null, false, false);
    assertEquals(
        "This channel's template has no version yet: build it first.",
        conflict("erin", () -> template.edit(erin, app, new Ask.Open(), facts)));
    assertEquals(List.of(), template.edits().all());
    assertEquals(List.of(), facts.asked);
  }

  @Test
  void anEditOpenedTellsTheChannelItIsOpeningAndTheSameAskAgainBeginsNothing() {
    facts.failure = new EnvironmentStore.Failure("save", finn, SAVED, "It broke.", null);
    var events = ChannelStoreTest.eventCount(db);

    var asked = Acting.by(admin("erin"), () -> template.edit(erin, app, new Ask.Open(), facts));

    assertTrue(asked.began());
    assertEquals(List.of(new FakeFacts.Asked("app", null, AT)), facts.asked);
    assertEquals(
        Map.of(
            "state",
            "ready",
            "version",
            "v4",
            "stale",
            false,
            "editing",
            Map.of("by", erin, "since", "2026-12-12T10:00:00.000Z", "phase", "opening")),
        asked.environment().get("template"),
        "the failure before it is no longer the last word");
    assertEquals(events + 1, ChannelStoreTest.eventCount(db));
    assertEquals(asked.seq(), lastEventSeq());
    assertEquals(editingOf(asked.environment()), editingOf(lastTold()));

    facts.template = FakeFacts.template(State.BUILDING, null, false, true);
    var again = Acting.by(admin("erin"), () -> template.edit(erin, app, new Ask.Open(), facts));

    assertFalse(again.began(), "their own edit is open already, whatever the template says now");
    assertEquals(log.position(), again.seq());
    assertEquals(events + 1, ChannelStoreTest.eventCount(db));
    assertEquals(1, facts.asked.size());
    assertEquals(
        "Someone else is editing this channel's template: take it over to edit it.",
        conflict("finn", () -> template.edit(finn, app, new Ask.Open(), facts)));
  }

  @Test
  void aSaveADiscardAndATakeOverEachTellTheirPhaseOnceAtTheAnswersCursor() {
    var expected = new LinkedHashMap<Ask, Map<String, Object>>();
    expected.put(new Ask.Save("Added jq."), editing(erin, AT, "saving"));
    expected.put(new Ask.Discard(), editing(erin, AT, "discarding"));
    expected.forEach(
        (ask, editing) -> {
          open(erin);
          var events = ChannelStoreTest.eventCount(db);

          var asked = Acting.by(admin("erin"), () -> template.edit(erin, app, ask, facts));

          assertTrue(asked.began());
          assertEquals(editing, editingOf(asked.environment()));
          assertEquals(editing, editingOf(lastTold()));
          assertEquals(events + 1, ChannelStoreTest.eventCount(db));
          assertEquals(asked.seq(), lastEventSeq());
          template.edits().closed("app", TemplateEdits.Phase.SAVING);
          template.edits().closed("app", TemplateEdits.Phase.DISCARDING);
        });
    open(erin);
    clock.set(LATER);

    var taken =
        Acting.by(admin("finn"), () -> template.edit(finn, app, new Ask.TakeOver(erin), facts));

    var editing = new LinkedHashMap<String, Object>(editing(finn, LATER, "taking_over"));
    editing.put("from", erin);
    assertEquals(editing, editingOf(taken.environment()));
    assertEquals(editing, editingOf(lastTold()));
    assertEquals(taken.seq(), lastEventSeq());
    assertEquals(new FakeFacts.Asked("app", null, LATER), facts.asked.getLast());
  }

  @Test
  void aVerbRefusedByTheEditWritesNothingAndTellsNothing() {
    open(erin);
    var events = ChannelStoreTest.eventCount(db);
    var asked = facts.asked.size();

    assertEquals(
        "Only the person who opened this edit saves or discards it: take it over first.",
        assertThrows(
                MessagingRefusedException.class,
                () ->
                    Acting.by(
                        admin("finn"), () -> template.edit(finn, app, new Ask.Discard(), facts)))
            .getMessage());
    assertEquals(
        "You hold this edit already.",
        conflict("erin", () -> template.edit(erin, app, new Ask.TakeOver(erin), facts)));

    assertEquals(events, ChannelStoreTest.eventCount(db));
    assertEquals(asked, facts.asked.size());
  }

  /**
   * An idle edit whose template does not run is stopped, with when the server stopped it when it
   * did (rule 18); one a verb runs on says the verb; and a box that cannot say whether the template
   * runs does not say stopped.
   */
  @Test
  void anOpenEditIsSaidOpenWhileItsTemplateRunsAndStoppedWhileItDoesNot() {
    open(erin);
    assertEquals(editing(erin, AT, "open"), editingOf(read("ada")));

    facts.template = FakeFacts.template(State.READY, "v4", false, false);
    assertEquals(editing(erin, AT, "stopped"), editingOf(read("ada")));

    template.edits().rested("app", LATER);
    var left = new LinkedHashMap<String, Object>(editing(erin, AT, "stopped"));
    left.put("left_at", "2026-12-12T10:05:00.000Z");
    assertEquals(left, editingOf(read("ada")));

    facts.template = FakeFacts.template(State.READY, "v4", false, true);
    assertEquals(
        editing(erin, AT, "open"),
        editingOf(read("ada")),
        "left_at is said only of a template that is stopped");

    facts.template = EnvironmentStore.Template.unavailable();
    assertEquals(editing(erin, AT, "open"), editingOf(read("ada")));

    facts.template = FakeFacts.template(State.READY, "v4", false, false);
    Acting.by(admin("erin"), () -> template.edit(erin, app, new Ask.Save("Added jq."), facts));
    assertEquals(editing(erin, AT, "saving"), editingOf(read("ada")));
  }

  @Test
  void anEditOfSomeoneTheRosterLacksIsSailsAndSoIsWhomItIsTakenFrom() {
    template.edits().reconcile("app", TemplateEdits.Seen.marked("ghost", SAVED, true, true));
    assertEquals(editing("sail", SAVED, "open"), editingOf(read("ada")));

    Acting.by(admin("erin"), () -> template.edit(erin, app, new Ask.TakeOver("sail"), facts));

    var editing = new LinkedHashMap<String, Object>(editing(erin, AT, "taking_over"));
    editing.put("from", "sail");
    assertEquals(editing, editingOf(read("ada")));
  }

  /**
   * The last verb that failed is said to every member alike (which, who asked, when), and why only
   * to a reader who builds and edits the template, in their own answer and never in the event.
   */
  @Test
  void aFailedVerbIsSaidToEveryMemberAndItsReasonOnlyToOneWhoBuildsAndEdits() {
    facts.failure =
        new EnvironmentStore.Failure(
            "save",
            erin,
            SAVED,
            "Could not push to https://erin:ghp_secret@github.com/acme/app.git",
            List.of(Map.of("words", "Check https://x:ghp_secret@github.com/acme/app.git")));
    var shared = Map.of("verb", "save", "by", erin, "at", "2026-12-12T09:00:00.000Z");

    assertTrue(environments.retell(app, facts));

    assertEquals(shared, ((Map<?, ?>) lastTold().get("template")).get("failed"));
    assertEquals(shared, ((Map<?, ?>) read("ada").get("template")).get("failed"));
    var own = new LinkedHashMap<String, Object>(shared);
    own.put("reason", "Could not push to https://github.com/acme/app.git");
    own.put("remedy", List.of(Map.of("words", "Check https://github.com/acme/app.git")));
    assertEquals(
        own,
        ((Map<?, ?>)
                Acting.by(admin("finn"), () -> environments.read(finn, app, facts))
                    .value()
                    .get("template"))
            .get("failed"));
    facts.failure = new EnvironmentStore.Failure("edit", erin, SAVED, "It broke.", null);
    assertEquals(
        Map.of("verb", "edit", "by", erin, "at", "2026-12-12T09:00:00.000Z", "reason", "It broke."),
        ((Map<?, ?>)
                Acting.by(admin("finn"), () -> environments.read(finn, app, facts))
                    .value()
                    .get("template"))
            .get("failed"));
  }

  @Test
  void aReaderMayBuildAndEditOnlyAsAnAdminOfAChannelThatIsSetUp() {
    assertEquals(
        Map.of("change", true, "set_up", false, "template", true),
        Acting.by(admin("erin"), () -> environments.read(erin, app, facts)).value().get("may"));
    assertEquals(
        Map.of("change", true, "set_up", false, "template", false), read("ada").get("may"));
    assertEquals(
        Map.of("change", false, "set_up", true, "template", false),
        Acting.by(admin("erin"), () -> environments.read(erin, bare, facts)).value().get("may"));
  }

  @Test
  void theTemplatesTerminalIsItsEditorsAloneAtTheCursorItIsTrueAt() {
    assertEquals(
        "This channel's template has no edit open: Edit opens one.",
        conflict("erin", () -> template.typed(erin, app)));
    open(erin);

    assertEquals(
        new Positioned<>("app", log.position()),
        Acting.by(admin("erin"), () -> template.typed(erin, app)));
    assertEquals(
        "Only the person editing this template opens its terminal.",
        assertThrows(
                MessagingRefusedException.class,
                () -> Acting.by(admin("finn"), () -> template.typed(finn, app)))
            .getMessage());
    Acting.by(admin("erin"), () -> template.edit(erin, app, new Ask.Discard(), facts));
    assertEquals(
        "This edit is being discarded.", conflict("erin", () -> template.typed(erin, app)));
    facts.template = null;
    assertEquals(
        "This edit is being discarded.",
        conflict("erin", () -> template.typed(erin, app)),
        "a ticket waits on no read of the template");
  }

  /** Every verb as person {@code id} asks it of {@code channel}, the terminal's included. */
  private List<Supplier<Object>> verbs(String id, String channel) {
    var verbs = new ArrayList<>(asks(id, channel));
    verbs.add(() -> template.typed(id, channel));
    return verbs;
  }

  /** The build and each verb of the edit as person {@code id} asks them of {@code channel}. */
  private List<Supplier<Object>> asks(String id, String channel) {
    return List.of(
        () -> template.build(id, channel, facts),
        () -> template.edit(id, channel, new Ask.Open(), facts),
        () -> template.edit(id, channel, new Ask.Save("Added jq."), facts),
        () -> template.edit(id, channel, new Ask.Discard(), facts),
        () -> template.edit(id, channel, new Ask.TakeOver(ada), facts));
  }

  private void open(String personId) {
    var handle = fdes.byId(personId).orElseThrow().handle();
    Acting.by(admin(handle), () -> template.edit(personId, app, new Ask.Open(), facts));
    template.edits().opened("app", new TemplateEdits.Mark(handle, AT));
  }

  private String conflict(String handle, Supplier<Object> verb) {
    return assertThrows(MessagingConflictException.class, () -> Acting.by(admin(handle), verb::get))
        .getMessage();
  }

  private Map<String, Object> read(String handle) {
    var id = fdes.byHandle(handle).orElseThrow().id();
    return Acting.by(member(handle), () -> environments.read(id, app, facts)).value();
  }

  private Map<String, Object> lastTold() {
    @SuppressWarnings("unchecked")
    var told =
        (Map<String, Object>)
            YamlUtil.parseMap((String) ChannelStoreTest.readEvents(db).getLast().get("payload"))
                .get("object");
    return told;
  }

  private long lastEventSeq() {
    return ((Number) ChannelStoreTest.readEvents(db).getLast().get("seq")).longValue();
  }

  private static Object editingOf(Map<String, Object> environment) {
    return ((Map<?, ?>) environment.get("template")).get("editing");
  }

  private static Map<String, Object> editing(String by, Instant since, String phase) {
    var editing = new LinkedHashMap<String, Object>();
    editing.put("by", by);
    editing.put("since", DateTimeUtils.format(since));
    editing.put("phase", phase);
    return editing;
  }

  private static Actor admin(String handle) {
    return person(handle, Role.ADMIN);
  }
}
