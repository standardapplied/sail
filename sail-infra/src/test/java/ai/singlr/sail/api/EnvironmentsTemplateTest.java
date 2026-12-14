/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateRecord;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.TemplateEdits.Ask;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

/**
 * A channel's template verbs through its Environments (V5a2, rule 19): each answered and told at
 * once from what the server knows, run by the box off the request as the person who asked, and told
 * again as the box finishes; a verb that failed said to everyone and why to those who build and
 * edit.
 */
class EnvironmentsTemplateTest {

  private static final String AT = "2026-12-12T10:00:00.000Z";

  private TemplateBench bench;

  @AfterEach
  void tearDown() {
    bench.close();
  }

  @Test
  void aBuildSaysBuildingAtOnceAtStepZeroWithItsGroupsThenTheBoxBuildsItAsItsBuilder() {
    start(null);
    bench.executor.hold();

    var asked = build("ada");

    var build = new LinkedHashMap<String, Object>();
    build.put("by", bench.ada);
    build.put("started_at", AT);
    build.put("step", 0);
    build.put("steps", TemplateBuild.STEPS);
    build.put("step_names", TemplateBuild.STEP_NAMES);
    build.put(
        "groups",
        List.of(
            Map.of("name", "container_created", "first_step", 1),
            Map.of("name", "tools_installed", "first_step", 5),
            Map.of("name", "runtimes_installed", "first_step", 10),
            Map.of("name", "repositories_cloned", "first_step", 11),
            Map.of("name", "services_set_up", "first_step", 13),
            Map.of("name", "agents_installed", "first_step", 15),
            Map.of("name", "ready", "first_step", 17)));
    assertTrue(asked.began());
    assertEquals(
        Map.of("state", "building", "stale", false, "build", build),
        asked.environment().get("template"));
    assertEquals(asked.environment().get("template"), bench.told().getLast());
    assertEquals(bench.stores.streamLog().position(), asked.seq());
    assertEquals(List.of(), bench.box.calls, "no request asks the box");

    var again = build("erin");
    assertFalse(again.began(), "it is building already");
    assertEquals(asked.seq(), again.seq());
    assertEquals(2, bench.told().size(), "the pass, then building: nothing more");

    bench.executor.release();
    assertEquals(
        List.of(new FakeTemplates.Call("build", "app", "ada", List.of())), bench.box.calls);
    assertEquals(2, bench.told().size(), "the build's record says what was told already");
    bench.box.built("app", "v1");
    bench.environments.moved("app");
    bench.executor.quiesce();
    assertEquals(
        List.of("ready", "v1", AT),
        List.of(
            bench.told().getLast().get("state"),
            bench.told().getLast().get("version"),
            ((Map<?, ?>) bench.told().getLast().get("build")).get("ended_at")));
  }

  @Test
  void aBuildThatCannotBeginEndsAtStepZeroWithItsReasonAndIsNoLongerSaidBuilding() {
    start(null);
    var failure = Remedied.state("ada stores no token for github.com.", Remedy.of("Add one."));
    bench.box.failure = failure;

    build("ada");
    bench.executor.quiesce();

    assertEquals(
        List.of(
            new FakeTemplates.Call("build", "app", "ada", List.of()),
            new FakeTemplates.Call(
                "neverBegan", "app", "ada", List.of("ada", TemplateBench.AT, failure))),
        bench.box.calls);
    var told = bench.told().getLast();
    assertEquals("failed", told.get("state"));
    var build = (Map<?, ?>) told.get("build");
    assertEquals(
        List.of(0, AT, "ada stores no token for github.com.", Remedy.of("Add one.").toMaps()),
        List.of(
            build.get("step"), build.get("ended_at"), build.get("reason"), build.get("remedy")));
    assertEquals(told, bench.read("ada"), "the build asked is no longer laid over what was read");
  }

  /**
   * The build asked is laid over what was read until the template is read again after it: a reader
   * while the build's end is being read (here, at that very read) still reads it building, never
   * the template as it was before the build ({@code missing}), and once it is read, its end.
   */
  @Test
  void aBuildThatEndedIsNeverReadAsTheTemplateWasBeforeIt() {
    start(null);
    bench.box.failure =
        Remedied.state("ada stores no token for github.com.", Remedy.of("Add one."));
    var seen = new ArrayList<Object>();
    bench.box.onVerb = () -> bench.box.onRead = () -> seen.add(bench.read("ada").get("state"));

    build("ada");
    bench.executor.quiesce();

    assertEquals(List.of("building"), seen);
    assertEquals("failed", bench.told().getLast().get("state"));
    assertEquals(bench.told().getLast(), bench.read("ada"));
  }

  @Test
  void aBuildThatFailsOverAVersionStillCurrentSaysReadyWithTheBuildsReason() {
    start("v1");
    Acting.as(
        "ada",
        () ->
            new ProjectStore(bench.db)
                .writeSection(
                    "app",
                    ProjectDefinition.Section.REPOS,
                    "[{\"url\":\"https://github.com/acme/app.git\",\"path\":\"app\"}]",
                    null));
    bench.box.failure = Remedied.state("This box has no ZFS pool.", Remedy.NONE);

    build("ada");
    bench.executor.quiesce();

    var told = bench.told().getLast();
    assertEquals(
        List.of("ready", "v1", true, "This box has no ZFS pool."),
        List.of(
            told.get("state"),
            told.get("version"),
            told.get("stale"),
            ((Map<?, ?>) told.get("build")).get("reason")));
  }

  @Test
  void aBuildRefusedOrOneWhoseEventCannotBeWrittenLeavesNothingSaidBuilding() {
    start(null);

    assertEquals(
        "Only an admin who is a member of this channel builds and edits its template.",
        assertThrows(
                MessagingRefusedException.class,
                () ->
                    Actor.call(
                        new Actor("bob", Role.MEMBER, Actor.Lane.API),
                        () -> bench.environments.build(bench.bob, bench.channel)))
            .getMessage());
    bench.db.execute(
        "CREATE TRIGGER no_events BEFORE INSERT ON stream_events"
            + " BEGIN SELECT RAISE(ABORT, 'the log is full'); END");
    assertThrows(RuntimeException.class, () -> build("ada"));
    bench.db.execute("DROP TRIGGER no_events");
    bench.executor.quiesce();

    assertEquals(Map.of("state", "missing", "stale", false), bench.read("ada"));
    assertEquals(List.of(), bench.box.calls);
    assertTrue(build("ada").began(), "and it is asked again as if never asked");
  }

  @Test
  void anEditIsToldOpeningThenOpenThenSavingThenItsNewVersion() {
    start("v1");
    bench.executor.hold();

    var asked = bench.edit("ada", new Ask.Open());

    assertTrue(asked.began());
    assertEquals(editing(bench.ada, "opening"), editingOf(asked.environment()));
    assertEquals(List.of(), bench.box.calls, "no request asks the box");
    assertFalse(bench.edit("ada", new Ask.Open()).began(), "their own edit is being opened");
    bench.executor.release();
    assertEquals(
        List.of(new FakeTemplates.Call("open", "app", "ada", List.of("ada"))), bench.box.calls);

    bench.executor.hold();
    var saving = bench.edit("ada", new Ask.Save("Added jq."));
    assertEquals(editing(bench.ada, "saving"), editingOf(saving.environment()));
    assertEquals(bench.stores.streamLog().position(), saving.seq());
    bench.executor.release();

    assertEquals(List.of("none", "opening", "open", "saving", "none"), phases());
    var saved = bench.told().getLast();
    assertEquals(
        List.of("ready", "v2", bench.ada, AT, "Added jq."),
        List.of(
            saved.get("state"),
            saved.get("version"),
            saved.get("saved_by"),
            saved.get("saved_at"),
            saved.get("note")));
    assertEquals(
        new FakeTemplates.Call("save", "app", "ada", List.of("ada", "Added jq.")),
        bench.box.calls.getLast());
  }

  @Test
  void aDiscardIsToldDiscardingThenTheEditIsGone() {
    start("v1");
    bench.opened("ada");

    bench.edit("ada", new Ask.Discard());
    bench.executor.quiesce();

    assertEquals(List.of("none", "opening", "open", "discarding", "none"), phases());
    assertEquals("v1", bench.told().getLast().get("version"));
    assertEquals(
        new FakeTemplates.Call("discard", "app", "ada", List.of()), bench.box.calls.getLast());
  }

  @Test
  void aTakeOverIsToldByItsNewEditorThenStoppedUntilTheyOpenItsTerminal() {
    start("v1");
    bench.opened("ada");
    bench.executor.hold();

    var taken = bench.edit("erin", new Ask.TakeOver(bench.ada));

    var takingOver = new LinkedHashMap<>(editing(bench.erin, "taking_over"));
    takingOver.put("from", bench.ada);
    assertEquals(takingOver, editingOf(taken.environment()));
    bench.executor.release();
    assertEquals(editing(bench.erin, "stopped"), bench.told().getLast().get("editing"));
    assertEquals(
        "Only the person editing this template opens its terminal.",
        assertThrows(
                MessagingRefusedException.class,
                () ->
                    Actor.call(
                        TemplateBench.admin("ada"),
                        () -> bench.environments.typed(bench.ada, bench.channel)))
            .getMessage(),
        "not its editor any more");

    var typed = bench.ticketed("erin");
    bench.executor.quiesce();

    assertEquals(new Positioned<>("app", typed.seq()), typed);
    assertEquals(
        new FakeTemplates.Call("resume", "app", "erin", List.of()), bench.box.calls.getLast());
    assertEquals(List.of("none", "opening", "open", "taking_over", "stopped", "open"), phases());
  }

  @Test
  void aTicketStartsTheTemplateOnlyWhenItIsNotKnownToRun() {
    start("v1");
    assertEquals(
        "This channel's template has no edit open: Edit opens one.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    Actor.call(
                        TemplateBench.admin("ada"),
                        () -> bench.environments.typed(bench.ada, bench.channel)))
            .getMessage());
    bench.opened("ada");

    bench.ticketed("ada");
    bench.executor.quiesce();

    assertEquals(List.of("open"), bench.box.verbs(), "it runs: nothing to start");
  }

  /**
   * A verb that failed is said to every member (which, who asked, when) and why to one who builds
   * and edits, in their own read; the next verb accepted is the last word instead.
   */
  @Test
  void aVerbThatFailedIsToldToEveryoneItsReasonToAnAdminAndForgottenByTheNextVerb() {
    start("v1");
    bench.box.failure = Remedied.state("The pool is full.", Remedy.of("Free some space."));

    bench.edit("ada", new Ask.Open());
    bench.executor.quiesce();

    var shared = Map.of("verb", "edit", "by", bench.ada, "at", AT);
    assertEquals(List.of("none", "opening", "none"), phases());
    assertEquals(shared, bench.told().getLast().get("failed"));
    var own = new LinkedHashMap<String, Object>(shared);
    own.put("reason", "The pool is full.");
    own.put("remedy", Remedy.of("Free some space.").toMaps());
    assertEquals(own, bench.read("erin").get("failed"));
    var bobs =
        (Map<?, ?>)
            Actor.call(
                    new Actor("bob", Role.MEMBER, Actor.Lane.API),
                    () -> bench.environments.read(bench.bob, bench.channel))
                .value()
                .get("template");
    assertEquals(shared, bobs.get("failed"));

    bench.box.failure = null;
    bench.executor.hold();
    var next = bench.edit("erin", new Ask.Open());
    assertFalse(((Map<?, ?>) next.environment().get("template")).containsKey("failed"));
    assertFalse(bench.told().getLast().containsKey("failed"));
    bench.executor.release();
  }

  /**
   * A verb whose event cannot be written was not asked: the failure before it is still the
   * template's last word, since nothing took its place.
   */
  @Test
  void aVerbWhoseEventCannotBeWrittenForgetsNoEarlierFailure() {
    start("v1");
    bench.box.failure = Remedied.state("The pool is full.", Remedy.NONE);
    bench.edit("ada", new Ask.Open());
    bench.executor.quiesce();
    bench.box.failure = null;
    bench.db.execute(
        "CREATE TRIGGER no_events BEFORE INSERT ON stream_events"
            + " BEGIN SELECT RAISE(ABORT, 'the log is full'); END");

    assertThrows(RuntimeException.class, () -> bench.edit("erin", new Ask.Open()));

    bench.db.execute("DROP TRIGGER no_events");
    bench.executor.quiesce();
    assertEquals(Optional.empty(), bench.held(), "no edit was asked");
    var failed = new LinkedHashMap<String, Object>();
    failed.put("verb", "edit");
    failed.put("by", bench.ada);
    failed.put("at", AT);
    failed.put("reason", "The pool is full.");
    assertEquals(failed, bench.read("erin").get("failed"));
  }

  /**
   * Build Again after a build that failed: a template its failed build left stale is built again;
   * one whose version was built from the definition as it is has nothing to build, whatever its
   * last build ended in, since the engine would build nothing either.
   */
  @Test
  void aStaleTemplateWhoseLastBuildFailedIsBuiltAgainAndOneBuiltFromTheDefinitionAsItIsIsNot() {
    start("v1");
    bench.box.failure = Remedied.state("This box has no ZFS pool.", Remedy.NONE);
    Acting.as(
        "ada",
        () ->
            new ProjectStore(bench.db)
                .writeSection(
                    "app",
                    ProjectDefinition.Section.REPOS,
                    "[{\"url\":\"https://github.com/acme/app.git\",\"path\":\"app\"}]",
                    null));
    build("ada");
    bench.executor.quiesce();
    bench.box.failure = null;
    var failed = bench.read("ada");
    assertEquals(
        List.of("ready", true, "This box has no ZFS pool."),
        List.of(
            failed.get("state"),
            failed.get("stale"),
            ((Map<?, ?>) failed.get("build")).get("reason")));

    assertTrue(build("ada").began(), "stale, so it is built again");
    bench.executor.quiesce();
    assertEquals(
        new FakeTemplates.Call("build", "app", "ada", List.of()), bench.box.calls.getLast());

    bench.box.hold(bench.definition("app"), "v1");
    bench.box.ended(
        "app",
        TemplateRecord.started("ada", TemplateBench.AT, TemplateBuild.STEPS)
            .ended(
                TemplateRecord.Outcome.FAILED,
                TemplateBench.AT,
                "This box has no ZFS pool.",
                Remedy.NONE));
    bench.environments.pass();
    var reverted = bench.read("ada");
    assertEquals(
        List.of("ready", false, "This box has no ZFS pool."),
        List.of(
            reverted.get("state"),
            reverted.get("stale"),
            ((Map<?, ?>) reverted.get("build")).get("reason")));
    assertEquals(
        "This channel's template is built from the Environment as it is: there is nothing to"
            + " build.",
        assertThrows(MessagingConflictException.class, () -> build("ada")).getMessage());
  }

  private void start(String version) {
    bench = new TemplateBench(version);
    bench.environments.pass();
  }

  private EnvironmentStore.Asked build(String handle) {
    var id = bench.stores.fdes().byHandle(handle).orElseThrow().id();
    return Actor.call(
        TemplateBench.admin(handle), () -> bench.environments.build(id, bench.channel));
  }

  /** The phase of the edit in each event told, {@code none} where it says no edit. */
  private List<String> phases() {
    return bench.told().stream()
        .map(template -> template.get("editing"))
        .map(editing -> editing == null ? "none" : (String) ((Map<?, ?>) editing).get("phase"))
        .toList();
  }

  private static Object editingOf(Map<String, Object> environment) {
    return ((Map<?, ?>) environment.get("template")).get("editing");
  }

  private static Map<String, Object> editing(String by, String phase) {
    var editing = new LinkedHashMap<String, Object>();
    editing.put("by", by);
    editing.put("since", AT);
    editing.put("phase", phase);
    return editing;
  }
}
