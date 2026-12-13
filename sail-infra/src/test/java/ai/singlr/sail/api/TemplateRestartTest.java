/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.TemplateRecord;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.TemplateEdits;
import ai.singlr.sail.store.TemplateEdits.Ask;
import ai.singlr.sail.store.TemplateEdits.Phase;
import ai.singlr.sail.store.TemplateTypists;
import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

/**
 * A restart (wire 4l): an edit is stored, so it is open after as before; a verb the restart cut is
 * run again from its start as the server starts; a build it cut reads as its record says once the
 * build service ended it; and what was only remembered (a build asked that had not begun, the last
 * failure) is forgotten.
 */
class TemplateRestartTest {

  private TemplateBench bench;

  @AfterEach
  void tearDown() {
    bench.close();
  }

  @Test
  void aServerThatStartsRunsAgainEachVerbTheLastOneCut() throws Exception {
    bench = new TemplateBench("v1");
    bench.environments.pass();

    bench.cut(() -> bench.edit("ada", new Ask.Open()));
    assertEquals(Phase.OPENING, bench.held().orElseThrow().phase());
    restart();
    assertEquals(new FakeTemplates.Call("open", "app", "sail", List.of("ada")), last());
    assertEquals(Phase.OPEN, bench.held().orElseThrow().phase());
    assertEquals("open", ((Map<?, ?>) bench.told().getLast().get("editing")).get("phase"));

    bench.cut(() -> bench.edit("erin", new Ask.TakeOver(bench.ada)));
    restart();
    assertEquals(
        new FakeTemplates.Call("takeOver", "app", "sail", List.of("erin", TemplateBench.AT)),
        last());
    assertEquals(
        Optional.of(
            new TemplateEdits.Edit(
                bench.channel,
                bench.erin,
                TemplateBench.AT,
                Phase.OPEN,
                null,
                null,
                null,
                null,
                new TemplateEdits.Mark("erin", TemplateBench.AT))),
        bench.held());

    bench.cut(() -> bench.edit("erin", new Ask.Discard()));
    restart();
    assertEquals(new FakeTemplates.Call("discard", "app", "sail", List.of()), last());
    assertEquals(Optional.empty(), bench.held());

    bench.opened("ada");
    bench.cut(() -> bench.edit("ada", new Ask.Save("Added jq.")));
    restart();
    assertEquals(
        new FakeTemplates.Call("save", "app", "sail", List.of("ada", "Added jq.")), last());
    assertEquals(Optional.empty(), bench.held());
    assertEquals("v2", bench.told().getLast().get("version"));
  }

  /**
   * A save or a discard the box had finished when the server stopped, before it settled the edit:
   * the edit closes, the box is asked nothing again, and nothing is said to have failed.
   */
  @Test
  void aSaveOrADiscardTheBoxFinishedBeforeTheRestartIsOnlySettledAndNothingIsSaidFailed()
      throws Exception {
    bench = new TemplateBench("v1");
    bench.environments.pass();
    bench.opened("ada");
    bench.cut(() -> bench.edit("ada", new Ask.Save("Added jq.")));
    bench.box.save("app", "ada", "Added jq.", new TemplateEdit.Editing("ada", TemplateBench.AT));
    var saved = List.copyOf(bench.box.calls);

    restart();

    assertEquals(saved, bench.box.calls, "the box is not asked to save what it saved");
    assertEquals(Optional.empty(), bench.held());
    assertEquals(List.of("v2", false, false), versionEditingFailed());

    bench.opened("erin");
    bench.cut(() -> bench.edit("erin", new Ask.Discard()));
    bench.box.discardedOnTheBox("app");
    var discarded = List.copyOf(bench.box.calls);

    restart();

    assertEquals(discarded, bench.box.calls, "nor to discard what it discarded");
    assertEquals(Optional.empty(), bench.held());
    assertEquals(List.of("v2", false, false), versionEditingFailed());
  }

  /**
   * The box finished a discard, the server stopped before it settled the edit, and someone opened
   * another edit with the command line before it started again: the row stood for the edit that was
   * discarded, so the restart only settles it. The edit open now is asked nothing, is adopted as
   * its opener's, and nothing is said to have failed. The same for a save.
   */
  @Test
  void aSaveOrADiscardCutByARestartNeverActsOnAnEditOpenedOnTheBoxSince() throws Exception {
    bench = new TemplateBench("v1");
    bench.environments.pass();
    bench.opened("ada");
    bench.cut(() -> bench.edit("ada", new Ask.Discard()));
    bench.box.discardedOnTheBox("app");
    var erins = new TemplateEdit.Editing("erin", TemplateBench.AT.plusSeconds(60));
    bench.box.editedOnTheBox("app", erins.by(), erins.since());
    var asked = List.copyOf(bench.box.calls);

    restart();

    assertEquals(asked, bench.box.calls, "erin's work is not discarded as ada's");
    assertEquals(Optional.of(erins), bench.box.mark("app"));
    assertEquals(
        List.of(bench.erin, Phase.OPEN, new TemplateEdits.Mark("erin", erins.since())),
        List.of(heldNow().editor(), heldNow().phase(), heldNow().mark()));
    assertEquals(List.of("v1", true, false), versionEditingFailed());

    bench.cut(() -> bench.edit("erin", new Ask.Save("Added jq.")));
    bench.box.save("app", "erin", "Added jq.", erins);
    var adas = new TemplateEdit.Editing("ada", TemplateBench.AT.plusSeconds(120));
    bench.box.editedOnTheBox("app", adas.by(), adas.since());
    var saved = List.copyOf(bench.box.calls);

    restart();

    assertEquals(saved, bench.box.calls, "nor is ada's half-done edit saved as erin's");
    assertEquals(Optional.of(adas), bench.box.mark("app"));
    assertEquals(
        List.of(bench.ada, Phase.OPEN, new TemplateEdits.Mark("ada", adas.since())),
        List.of(heldNow().editor(), heldNow().phase(), heldNow().mark()));
    assertEquals(List.of("v2", true, false), versionEditingFailed());
  }

  /**
   * A take-over the restart cut, of an edit that was closed on the box and another opened there
   * before the server came back: there is nothing of it to take over, so the row is only settled,
   * the edit open now is left running and adopted, and nothing is said to have failed.
   */
  @Test
  void aTakeOverCutByARestartOfAnEditClosedOnTheBoxSinceIsOnlySettled() throws Exception {
    bench = new TemplateBench("v1");
    bench.environments.pass();
    bench.opened("ada");
    bench.cut(() -> bench.edit("erin", new Ask.TakeOver(bench.ada)));
    bench.box.discardedOnTheBox("app");
    var adas = new TemplateEdit.Editing("ada", TemplateBench.AT.plusSeconds(60));
    bench.box.editedOnTheBox("app", adas.by(), adas.since());

    restart();

    assertEquals(Optional.of(adas), bench.box.mark("app"));
    assertTrue(bench.box.running("app"), "the edit open there is not stopped");
    assertEquals(
        List.of(bench.ada, Phase.OPEN, new TemplateEdits.Mark("ada", adas.since())),
        List.of(heldNow().editor(), heldNow().phase(), heldNow().mark()));
    assertEquals(List.of("v1", true, false), versionEditingFailed());
  }

  /**
   * A take-over the box had finished when the server stopped (the template is marked its new
   * editor's since the time the row says): run again, it does nothing there and the edit is theirs.
   */
  @Test
  void aTakeOverTheBoxFinishedBeforeTheRestartIsSettledAsDone() throws Exception {
    bench = new TemplateBench("v1");
    bench.environments.pass();
    bench.opened("ada");
    bench.cut(() -> bench.edit("erin", new Ask.TakeOver(bench.ada)));
    bench.box.takeOver(
        "app", "erin", TemplateBench.AT, new TemplateEdit.Editing("ada", TemplateBench.AT));
    bench.box.runs("app", true);

    restart();

    assertTrue(bench.box.running("app"), "the template its new editor started is not stopped");
    assertEquals(
        List.of(bench.erin, Phase.OPEN, new TemplateEdits.Mark("erin", TemplateBench.AT)),
        List.of(heldNow().editor(), heldNow().phase(), heldNow().mark()));
    assertEquals(List.of("v1", true, false), versionEditingFailed());
  }

  @Test
  void aCutSaveOfABoxThatCannotSayWhetherItsEditIsOpenIsRunAgain() throws Exception {
    bench = new TemplateBench("v1");
    bench.environments.pass();
    bench.opened("ada");
    bench.cut(() -> bench.edit("ada", new Ask.Save("Added jq.")));
    bench.box.unseen = new IOException("incus: the daemon did not answer");

    restart();

    assertEquals(
        new FakeTemplates.Call("save", "app", "sail", List.of("ada", "Added jq.")), last());
    assertEquals(Optional.empty(), bench.held());
    assertEquals(List.of("v2", false, false), versionEditingFailed());
  }

  @Test
  void aRestartInterruptedWhileItAsksTheBoxRunsNothingAndKeepsTheInterrupt() {
    bench = new TemplateBench("v1");
    bench.environments.pass();
    bench.opened("ada");
    bench.cut(() -> bench.edit("ada", new Ask.Save("Added jq.")));
    var asked = List.copyOf(bench.box.calls);
    bench.box.unseen = new InterruptedException();
    var inline =
        new TemplateJobs(
            bench.environments,
            new TemplateEdits(bench.db),
            bench.box,
            new TemplateNotes(),
            new TemplateTending(
                bench.environments,
                new TemplateEdits(bench.db),
                new TemplateTypists(bench.db),
                bench.box,
                bench.clock),
            Runnable::run,
            bench.clock);

    inline.recover(List.of(new EnvironmentStore.Linked(bench.channel, "app")));

    assertTrue(Thread.interrupted(), "the interrupt is kept for the caller");
    assertEquals(asked, bench.box.calls);
    assertEquals(Phase.SAVING, bench.held().orElseThrow().phase());
  }

  @Test
  void anOpenEditIsOpenAfterARestartAsBeforeAndNothingIsAskedOfTheBox() throws Exception {
    bench = new TemplateBench("v1");
    bench.environments.pass();
    bench.opened("ada");
    var told = bench.told();
    var asked = List.copyOf(bench.box.calls);

    restart();

    assertEquals(asked, bench.box.calls);
    assertEquals(told, bench.told(), "nothing moved, so nothing is told");
  }

  /**
   * A build that was running when the server stopped is ended by the build service as the next one
   * starts ({@code TemplateBuildService.endCutShort}): the Environment then says what its record
   * does, failed when no version is current.
   */
  @Test
  void aBuildCutByARestartReadsFailedWithItsReasonWhenNoVersionIsCurrent() {
    bench = new TemplateBench(null);
    bench.box.ended("app", cutShort());

    bench.restarted().pass();

    var told = bench.told().getLast();
    var build = (Map<?, ?>) told.get("build");
    assertEquals(
        List.of(
            "failed",
            7,
            "The build stopped before it finished: the runner restarted, or its process ended.",
            List.of(
                Map.of("text", "Build it again: it picks up at the step that did not finish."))),
        List.of(told.get("state"), build.get("step"), build.get("reason"), build.get("remedy")));
    assertFalse(told.containsKey("version"));
  }

  @Test
  void aBuildCutByARestartReadsReadyWithItsReasonWhenAVersionIsStillCurrent() {
    bench = new TemplateBench("v1");
    bench.box.ended("app", cutShort());

    bench.restarted().pass();

    var told = bench.told().getLast();
    assertEquals(
        List.of(
            "ready",
            "v1",
            "The build stopped before it finished: the runner restarted, or its process ended."),
        List.of(
            told.get("state"), told.get("version"), ((Map<?, ?>) told.get("build")).get("reason")));
  }

  @Test
  void aBuildAskedThatHadNotBegunAndTheLastFailureAreForgottenByARestart() {
    bench = new TemplateBench("v1");
    bench.environments.pass();
    bench.box.failure = Remedied.state("The pool is full.", Remedy.NONE);
    bench.opened("ada");
    assertEquals("edit", ((Map<?, ?>) bench.told().getLast().get("failed")).get("verb"));
    bench.box.failure = null;
    bench.box.hold(bench.definition("app"), null);
    bench.environments.pass();
    bench.cut(
        () ->
            Actor.run(
                TemplateBench.admin("ada"),
                () -> bench.environments.build(bench.ada, bench.channel)));
    assertEquals("building", bench.told().getLast().get("state"));

    bench.restarted().pass();

    assertEquals(
        Map.of("state", "missing", "stale", false),
        bench.told().getLast(),
        "the template says what it was, and no failure is its last word");
    assertEquals(List.of("open"), bench.box.verbs(), "the build never reached the box");
  }

  /** The version the channel was last told, and whether it was told an edit or a failure. */
  private List<Object> versionEditingFailed() {
    var told = bench.told().getLast();
    return List.of(told.get("version"), told.containsKey("editing"), told.containsKey("failed"));
  }

  private TemplateEdits.Edit heldNow() {
    return bench.held().orElseThrow();
  }

  private void restart() throws Exception {
    try (var passes = bench.restarted().start()) {
      bench.executor.quiesce();
    }
  }

  private FakeTemplates.Call last() {
    return bench.box.calls.getLast();
  }

  private static TemplateRecord cutShort() {
    return TemplateRecord.started("ada", TemplateBench.AT, TemplateBuild.STEPS)
        .at(7, TemplateBench.AT)
        .ended(
            TemplateRecord.Outcome.INTERRUPTED,
            TemplateBench.AT,
            TemplateBuild.CUT_SHORT,
            TemplateBuild.RESUMES);
  }
}
