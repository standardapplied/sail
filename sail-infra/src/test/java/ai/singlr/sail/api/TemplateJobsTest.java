/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.TemplateEdits;
import ai.singlr.sail.store.TemplateEdits.Ask;
import ai.singlr.sail.store.TemplateEdits.Edit;
import ai.singlr.sail.store.TemplateEdits.Mark;
import ai.singlr.sail.store.TemplateEdits.Phase;
import ai.singlr.sail.store.TemplateTypists;
import java.io.IOException;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * What the box does with a template verb off the request that asked it (V5a2, rule 19): each verb
 * settles its edit by what the box did, one that fails leaves the edit as it was and says why in
 * words for a person, and a restart runs again each verb it cut.
 */
class TemplateJobsTest {

  private static final Instant AT = TemplateBench.AT;
  private static final String UNFINISHED = "The runner could not finish that.";

  private TemplateBench bench;
  private TemplateNotes notes;
  private TemplateJobs jobs;

  @BeforeEach
  void setUp() {
    bench = new TemplateBench("v1");
    bench.environments.pass();
    notes = new TemplateNotes();
    jobs = jobs();
  }

  @AfterEach
  void tearDown() {
    bench.close();
  }

  @Test
  void anEditAskedIsOpenedOnTheBoxAsItsAskerAndSaidOpen() {
    cut("ada", new Ask.Open());

    run("ada");

    assertEquals(List.of(new FakeTemplates.Call("open", "app", "ada", List.of("ada"))), calls());
    assertEquals(Optional.of(edit(bench.ada, AT, Phase.OPEN)), bench.held());
    assertEquals(Optional.empty(), notes.failure("app"));
    assertEquals(
        Map.of("by", bench.ada, "since", "2026-12-12T10:00:00.000Z", "phase", "open"),
        bench.told().getLast().get("editing"));
  }

  @Test
  void anEditTheBoxCouldNotOpenIsNoEditAndSaysWhyInItsWordsAndRemedy() {
    cut("ada", new Ask.Open());
    bench.box.failure = Remedied.state("The pool is full.", Remedy.of("Free some space."));
    bench.clock.advance(Duration.ofSeconds(9));

    run("ada");

    assertEquals(Optional.empty(), bench.held());
    assertEquals(
        Optional.of(
            new EnvironmentStore.Failure(
                "edit",
                bench.ada,
                AT.plusSeconds(9),
                "The pool is full.",
                Remedy.of("Free some space.").toMaps())),
        notes.failure("app"));
    assertEquals(false, bench.told().getLast().containsKey("editing"));
  }

  @Test
  void aFailureNotWrittenForAPersonIsSaidAsTheRunnersWithNoRemedy() {
    cut("ada", new Ask.Open());
    bench.box.failure = new IOException("incus: exit status 1: /dev/zfs: permission denied");

    run("ada");

    assertEquals(Optional.empty(), bench.held());
    assertEquals(
        Optional.of(new EnvironmentStore.Failure("edit", bench.ada, AT, UNFINISHED, null)),
        notes.failure("app"));
  }

  /**
   * Someone opened an edit with the command line in the moment between the ask and its job: the
   * edit is theirs, adopted as the box says it, and the one asked is refused in words.
   */
  @Test
  void anEditOpenedOnTheBoxAMomentBeforeIsItsOpenersAndTheOneAskedIsRefused() {
    cut("ada", new Ask.Open());
    bench.box.editedOnTheBox("app", "erin", AT.minusSeconds(5));

    run("ada");

    assertEquals(Optional.of(edit(bench.erin, AT.minusSeconds(5), Phase.OPEN)), bench.held());
    assertEquals(
        Optional.of(
            new EnvironmentStore.Failure(
                "edit",
                bench.ada,
                AT,
                "Someone else opened an edit of this template on the box a moment ago.",
                null)),
        notes.failure("app"));
    assertEquals(
        Map.of("by", bench.erin, "since", "2026-12-12T09:59:55.000Z", "phase", "open"),
        bench.told().getLast().get("editing"));
  }

  @Test
  void anEditItsAskerOpenedOnTheBoxThemselvesIsTheirs() {
    cut("ada", new Ask.Open());
    bench.box.editedOnTheBox("app", "ada", AT.minusSeconds(5));

    run("ada");

    assertEquals(
        Optional.of(edit(bench.ada, AT, Phase.OPEN, new Mark("ada", AT.minusSeconds(5)))),
        bench.held(),
        "hers since she asked, under the mark the box opened it by");
    assertEquals(Optional.empty(), notes.failure("app"));
  }

  @Test
  void aSaveClosesTheEditAndOneThatFailsLeavesItOpenWithItsChanges() {
    bench.opened("ada");
    cut("ada", new Ask.Save("Added jq."));
    bench.box.failure = Remedied.state("A token is in /root/.netrc.", Remedy.of("Remove it."));

    run("ada");

    assertEquals(Optional.of(edit(bench.ada, AT, Phase.OPEN)), bench.held());
    assertEquals(
        Optional.of(
            new EnvironmentStore.Failure(
                "save",
                bench.ada,
                AT,
                "A token is in /root/.netrc.",
                Remedy.of("Remove it.").toMaps())),
        notes.failure("app"));
    assertTrue(bench.box.mark("app").isPresent(), "the box still holds the edit");

    bench.box.failure = null;
    cut("ada", new Ask.Save("Added jq."));
    run("ada");

    assertEquals(
        new FakeTemplates.Call("save", "app", "ada", List.of("ada", "Added jq.")),
        calls().getLast());
    assertEquals(Optional.empty(), bench.held());
    var told = bench.told().getLast();
    assertEquals(
        List.of("v2", bench.ada, "2026-12-12T10:00:00.000Z", "Added jq.", false),
        List.of(
            told.get("version"),
            told.get("saved_by"),
            told.get("saved_at"),
            told.get("note"),
            told.containsKey("editing")));
  }

  @Test
  void aDiscardClosesTheEditAndOneThatFailsLeavesItOpen() {
    bench.opened("ada");
    cut("ada", new Ask.Discard());
    bench.box.failure = new IOException("incus: restore failed");

    run("ada");

    assertEquals(Optional.of(edit(bench.ada, AT, Phase.OPEN)), bench.held());
    assertEquals(
        Optional.of(new EnvironmentStore.Failure("discard", bench.ada, AT, UNFINISHED, null)),
        notes.failure("app"));

    bench.box.failure = null;
    cut("ada", new Ask.Discard());
    run("ada");

    assertEquals(new FakeTemplates.Call("discard", "app", "ada", List.of()), calls().getLast());
    assertEquals(Optional.empty(), bench.held());
    assertEquals(false, bench.told().getLast().containsKey("editing"));
  }

  @Test
  void aTakeOverStopsTheTemplateForItsNewEditorAndOneThatFailsGivesTheEditBack() {
    bench.opened("ada");
    bench.clock.advance(Duration.ofMinutes(5));
    var later = AT.plus(Duration.ofMinutes(5));
    cut("erin", new Ask.TakeOver(bench.ada));
    bench.box.failure = new IOException("incus: stop failed");

    run("erin");

    assertEquals(Optional.of(edit(bench.ada, AT, Phase.OPEN)), bench.held());
    assertEquals(
        Optional.of(new EnvironmentStore.Failure("take_over", bench.erin, later, UNFINISHED, null)),
        notes.failure("app"));

    bench.box.failure = null;
    cut("erin", new Ask.TakeOver(bench.ada));
    run("erin");

    assertEquals(
        new FakeTemplates.Call("takeOver", "app", "erin", List.of("erin", later)),
        calls().getLast());
    assertEquals(Optional.of(edit(bench.erin, later, Phase.OPEN)), bench.held());
    assertEquals(
        Map.of("by", bench.erin, "since", "2026-12-12T10:05:00.000Z", "phase", "stopped"),
        bench.told().getLast().get("editing"),
        "the template was stopped, and runs again when its new editor opens a terminal");
  }

  @Test
  void aVerbOfAnEditorTheRosterNoLongerHoldsIsRefusedInWords() {
    cut("erin", new Ask.Open());
    bench.stores.fdes().remove(bench.erin);

    run("ada");

    assertEquals(List.of(), calls());
    assertEquals(Optional.empty(), bench.held());
    assertEquals(
        Optional.of(
            new EnvironmentStore.Failure(
                "edit", bench.erin, AT, "This edit's editor may no longer act on this box.", null)),
        notes.failure("app"));
  }

  @Test
  void aJobFoundWithNoVerbToRunAsksNothingOfTheBox() {
    bench.opened("ada");
    var before = calls();

    run("ada");
    Actor.run(TemplateBench.admin("ada"), () -> jobs.run("no-such-channel", "app"));
    bench.executor.quiesce();

    assertEquals(before, calls());
    assertEquals(Optional.of(edit(bench.ada, AT, Phase.OPEN)), bench.held());
  }

  @Test
  void aVerbInterruptedSettlesNothingAndKeepsTheInterrupt() {
    var inline =
        new TemplateJobs(
            bench.environments,
            new TemplateEdits(bench.db),
            bench.box,
            notes,
            tending(),
            Runnable::run,
            bench.clock);
    cut("ada", new Ask.Open());
    bench.box.failure = new InterruptedException();

    Actor.run(TemplateBench.admin("ada"), () -> inline.run(bench.channel, "app"));

    assertTrue(Thread.interrupted(), "the interrupt is kept for the caller");
    assertEquals(Optional.of(edit(bench.ada, AT, Phase.OPENING, null)), bench.held());
    assertEquals(Optional.empty(), notes.failure("app"));

    Actor.run(TemplateBench.admin("ada"), () -> inline.build("app", "ada", AT));
    assertTrue(Thread.interrupted());
    bench.box.failure = null;
    Actor.run(TemplateBench.admin("ada"), () -> inline.run(bench.channel, "app"));
    bench.box.failure = new InterruptedException();
    Actor.run(TemplateBench.admin("ada"), () -> inline.resume(bench.channel, "app", bench.ada));
    assertTrue(Thread.interrupted());
    assertEquals(
        List.of("open", "build", "open", "resume"), bench.box.verbs(), "and nothing is recorded");
  }

  /**
   * An edit closed on the box (discarded there with the command line) and another opened there, all
   * between a save's ask and its job: the job acts on the edit its row stands for, finds another,
   * and touches nothing of it. The row closes, since it is that edit no more, the save is said
   * failed in words, and what is open on the box is adopted as its opener's.
   */
  @Test
  void aSaveWhoseEditWasClosedOnTheBoxAndAnotherOpenedThereTouchesNothingAndSaysSo() {
    bench.opened("ada");
    cut("ada", new Ask.Save("Added jq."));
    var erins = replacedOnTheBoxBy("erin");

    run("ada");

    assertEquals(List.of(new TemplateEdit.Editing("ada", AT)), bench.box.marks);
    assertEquals(Optional.of(erins), bench.box.mark("app"), "erin's edit stands");
    assertEquals(
        Optional.of(
            new EnvironmentStore.Failure(
                "save",
                bench.ada,
                AT,
                "This edit was closed on the box, and another is open there now: nothing of it"
                    + " was saved or discarded.",
                null)),
        notes.failure("app"));
    assertEquals(Optional.of(edit(bench.erin, erins.since(), Phase.OPEN)), bench.held());
    assertEquals("v1", bench.told().getLast().get("version"), "nothing was saved");
  }

  @Test
  void aDiscardWhoseEditWasClosedOnTheBoxAndAnotherOpenedThereDiscardsNothingOfIt() {
    bench.opened("ada");
    cut("ada", new Ask.Discard());
    var erins = replacedOnTheBoxBy("erin");

    run("ada");

    assertEquals(Optional.of(erins), bench.box.mark("app"), "erin's work is not discarded");
    assertTrue(bench.box.running("app"), "nor is her template stopped");
    assertEquals(
        Optional.of(
            new EnvironmentStore.Failure(
                "discard", bench.ada, AT, TemplateJobs.CLOSED_ON_THE_BOX, null)),
        notes.failure("app"));
    assertEquals(Optional.of(edit(bench.erin, erins.since(), Phase.OPEN)), bench.held());
  }

  @Test
  void aTakeOverOfAnEditThatWasClosedOnTheBoxAndAnotherOpenedThereTakesNothingOver() {
    bench.opened("ada");
    cut("erin", new Ask.TakeOver(bench.ada));
    var ghosts = replacedOnTheBoxBy("ghost");

    run("erin");

    assertEquals(Optional.of(ghosts), bench.box.mark("app"));
    assertTrue(bench.box.running("app"), "the edit open there is not stopped");
    assertEquals(
        Optional.of(
            new EnvironmentStore.Failure(
                "take_over", bench.erin, AT, TemplateJobs.CLOSED_ON_THE_BOX, null)),
        notes.failure("app"));
    assertEquals(
        Optional.of(edit(null, ghosts.since(), Phase.OPEN, new Mark("ghost", ghosts.since()))),
        bench.held(),
        "what is open on the box is adopted as it says, here nobody's the roster holds");
  }

  /**
   * The template deleted from the box under an open edit: its editor's discard has nothing to
   * restore, so the edit closes and nothing is said to have failed.
   */
  @Test
  void aDiscardOfAnEditWhoseTemplateIsGoneFromTheBoxClosesItAndNothingIsSaidFailed() {
    bench.opened("ada");
    bench.box.lost("app");
    cut("ada", new Ask.Discard());

    run("ada");

    assertEquals(List.of("open"), bench.box.verbs(), "the box is asked to discard nothing");
    assertEquals(Optional.empty(), bench.held());
    assertEquals(Optional.empty(), notes.failure("app"));
    assertEquals(Map.of("state", "missing", "stale", false), bench.told().getLast());
  }

  /**
   * A failure that says nothing (an exception with no message) is the runner's in words, and the
   * edit is left as it was and its channel told, as after any failure.
   */
  @Test
  void aFailureThatSaysNothingIsSaidAsTheRunnersAndTheEditIsLeftAsItWas() {
    bench.opened("ada");
    cut("ada", new Ask.Save("Added jq."));
    bench.box.failure = new IllegalArgumentException();

    run("ada");

    assertEquals(Optional.of(edit(bench.ada, AT, Phase.OPEN)), bench.held());
    assertEquals(
        Optional.of(new EnvironmentStore.Failure("save", bench.ada, AT, UNFINISHED, null)),
        notes.failure("app"));
    assertEquals(
        Map.of("by", bench.ada, "since", "2026-12-12T10:00:00.000Z", "phase", "open"),
        bench.told().getLast().get("editing"),
        "its channel is told the edit is open again");
  }

  /**
   * The pass runs again a verb no job runs, never one whose job waits or runs: a save asked a
   * moment ago is not queued a second time, and so stays the verb its asker is answered for.
   */
  @Test
  void aVerbWhoseJobWaitsIsNotQueuedAgainAndOneWithNoJobIs() {
    var queued = new ArrayList<Runnable>();
    var held =
        new TemplateJobs(
            bench.environments,
            new TemplateEdits(bench.db),
            bench.box,
            notes,
            tending(),
            queued::add,
            bench.clock);
    var linked = List.of(new EnvironmentStore.Linked(bench.channel, "app"));
    bench.opened("ada");
    cut("ada", new Ask.Save("Added jq."));

    Actor.run(TemplateBench.admin("ada"), () -> held.run(bench.channel, "app"));
    held.recover(linked);

    assertEquals(1, queued.size(), "its job waits: the pass queues no other");
    queued.removeFirst().run();
    assertEquals(Optional.empty(), bench.held());

    bench.opened("ada");
    cut("ada", new Ask.Discard());
    held.recover(linked);
    assertEquals(1, queued.size(), "no job runs this one, so it is run again");
    queued.removeFirst().run();
    assertEquals(Optional.empty(), bench.held());
  }

  /**
   * A save asked again while the job of the one that failed before it is still telling its channel
   * is held by its own job, not let go when the earlier job ends: the pass runs no second job for
   * it, so what the channel is told, and its editor reads, is the failure the save ended in.
   */
  @Test
  void aVerbAskedAsTheJobBeforeItEndsIsRunOnceAndTheFailureItEndsInStaysSaid() {
    bench.opened("ada");
    bench.box.failure = Remedied.state("A token is in /root/.netrc.", Remedy.of("Remove it."));
    var askedAgain = new AtomicBoolean();
    bench.box.onRead =
        () -> {
          if (bench.box.verbs().contains("save")
              && bench.held().filter(edit -> edit.phase() == Phase.OPEN).isPresent()
              && askedAgain.compareAndSet(false, true)) {
            bench.executor.hold();
            bench.edit("ada", new Ask.Save("Added jq again."));
          }
        };

    bench.edit("ada", new Ask.Save("Added jq."));
    bench.executor.quiesce();
    bench.environments.pass();

    assertEquals(1, bench.executor.pendingCount(), "the second save's job alone waits");
    bench.executor.release();

    assertTrue(askedAgain.get(), "the second save was asked as the first one's job told it");
    assertEquals(
        List.of("open", "save", "save"), bench.box.verbs(), "each save asked the box once");
    assertEquals(
        Map.of("verb", "save", "by", bench.ada, "at", "2026-12-12T10:00:00.000Z"),
        bench.told().getLast().get("failed"));
    assertEquals(
        Map.of(
            "verb",
            "save",
            "by",
            bench.ada,
            "at",
            "2026-12-12T10:00:00.000Z",
            "reason",
            "A token is in /root/.netrc.",
            "remedy",
            Remedy.of("Remove it.").toMaps()),
        bench.read("ada").get("failed"));
  }

  /**
   * A pass that reads the edit in the moment a verb is written, before the verb's job is queued,
   * runs no job of its own for it: the channel is held from before the write.
   */
  @Test
  void aPassBetweenAVerbsWriteAndItsJobRunsNoSecondJob() {
    var queued = new ArrayList<Runnable>();
    var held =
        new TemplateJobs(
            bench.environments,
            new TemplateEdits(bench.db),
            bench.box,
            notes,
            tending(),
            queued::add,
            bench.clock);
    var linked = List.of(new EnvironmentStore.Linked(bench.channel, "app"));
    bench.opened("ada");

    var asked =
        Actor.call(
            TemplateBench.admin("ada"),
            () ->
                held.asking(
                    bench.channel,
                    () -> {
                      var written = new AtomicReference<EnvironmentStore.Asked>();
                      bench.cut(() -> written.set(bench.edit("ada", new Ask.Save("Added jq."))));
                      held.recover(linked);
                      return written.get();
                    }));

    assertTrue(asked.began());
    assertEquals(1, queued.size(), "the verb's own job alone");
    queued.removeFirst().run();
    assertEquals(Optional.empty(), bench.held());
    held.recover(linked);
    assertEquals(List.of(), queued, "nothing is held once the job ended, and nothing waits");
    cut("ada", new Ask.Open());
    held.recover(linked);
    assertEquals(1, queued.size(), "a verb no job holds is run again");
  }

  /**
   * The pass read a verb that then settled, and queued a job for it; a person asks the next verb
   * before that job runs. The pass's job finds a verb asked since it read and runs nothing: the
   * person's own job runs theirs, once, as them.
   */
  @Test
  void aPassJobQueuedBeforeAPersonAskedAgainRunsNothingOfTheirs() {
    var queued = new ArrayList<Runnable>();
    var held =
        new TemplateJobs(
            bench.environments,
            new TemplateEdits(bench.db),
            bench.box,
            notes,
            tending(),
            queued::add,
            bench.clock);
    bench.opened("ada");
    cut("ada", new Ask.Save("Added jq."));
    held.recover(List.of(new EnvironmentStore.Linked(bench.channel, "app")));
    new TemplateEdits(bench.db).reopened(bench.channel, Phase.SAVING);
    Actor.call(
        TemplateBench.admin("ada"),
        () ->
            held.asking(
                bench.channel,
                () -> {
                  var written = new AtomicReference<EnvironmentStore.Asked>();
                  bench.cut(() -> written.set(bench.edit("ada", new Ask.Save("Added jq again."))));
                  return written.get();
                }));
    var asked = calls().size();

    queued.removeFirst().run();
    assertEquals(asked, calls().size(), "the pass's job runs nothing");
    assertEquals(Phase.SAVING, bench.held().orElseThrow().phase());

    queued.removeFirst().run();
    assertEquals(
        new FakeTemplates.Call("save", "app", "ada", List.of("ada", "Added jq again.")),
        calls().getLast());
    assertEquals(asked + 1, calls().size());
  }

  /** A job the executor would not take holds nothing: the pass runs the verb again. */
  @Test
  void aJobTheExecutorRefusedLeavesItsVerbToThePass() {
    var queued = new ArrayList<Runnable>();
    var refuse = new AtomicBoolean(true);
    var held =
        new TemplateJobs(
            bench.environments,
            new TemplateEdits(bench.db),
            bench.box,
            notes,
            tending(),
            task -> {
              if (refuse.getAndSet(false)) {
                throw new RejectedExecutionException("The executor is shut down.");
              }
              queued.add(task);
            },
            bench.clock);
    bench.opened("ada");
    cut("ada", new Ask.Save("Added jq."));

    assertThrows(
        RejectedExecutionException.class,
        () -> Actor.run(TemplateBench.admin("ada"), () -> held.run(bench.channel, "app")));
    held.recover(List.of(new EnvironmentStore.Linked(bench.channel, "app")));

    assertEquals(1, queued.size());
  }

  /**
   * A verb the pass runs again that finds its edit no longer waiting on it (settled meanwhile, its
   * failure said) does nothing: it asks nothing of the box and forgets no failure.
   */
  @Test
  void aVerbRunAgainThatFindsItsEditSettledTouchesNothing() {
    var queued = new ArrayList<Runnable>();
    var held =
        new TemplateJobs(
            bench.environments,
            new TemplateEdits(bench.db),
            bench.box,
            notes,
            tending(),
            queued::add,
            bench.clock);
    bench.opened("ada");
    cut("ada", new Ask.Save("Added jq."));
    held.recover(List.of(new EnvironmentStore.Linked(bench.channel, "app")));
    var failure =
        new EnvironmentStore.Failure("save", bench.ada, AT, "A token is in /root/.netrc.", null);
    new TemplateEdits(bench.db).reopened(bench.channel, Phase.SAVING);
    notes.failed("app", failure);
    var asked = calls().size();

    queued.removeFirst().run();

    assertEquals(asked, calls().size(), "nothing is asked of the box");
    assertEquals(Optional.of(failure), notes.failure("app"));
    assertEquals(Optional.of(edit(bench.ada, AT, Phase.OPEN)), bench.held());
  }

  /**
   * Every terminal ticket asked of a stopped template asks it started: one start of a project waits
   * at a time, and another may be asked once that one began.
   */
  @Test
  void oneStartOfATemplateWaitsAtATimeHoweverManyAreAsked() {
    bench.opened("ada");
    bench.box.runs("app", false);
    bench.executor.hold();

    for (var asked = 0; asked < 3; asked++) {
      Actor.run(TemplateBench.admin("ada"), () -> jobs.resume(bench.channel, "app", bench.ada));
    }
    bench.executor.release();

    assertEquals(List.of("open", "resume"), bench.box.verbs());
    bench.box.runs("app", false);
    Actor.run(TemplateBench.admin("ada"), () -> jobs.resume(bench.channel, "app", bench.ada));
    bench.executor.quiesce();
    assertEquals(List.of("open", "resume", "resume"), bench.box.verbs());
  }

  /**
   * A start asked for someone's terminal starts the template only while the edit is theirs: one
   * taken over since they asked is not started for them, and its new editor's is started under the
   * mark the take-over wrote.
   */
  @Test
  void aStartAskedForSomeoneWhoIsNoLongerTheEditorStartsNothing() {
    bench.opened("ada");
    bench.box.runs("app", false);
    bench.executor.hold();
    Actor.run(TemplateBench.admin("ada"), () -> jobs.resume(bench.channel, "app", bench.ada));
    cut("erin", new Ask.TakeOver(bench.ada));
    bench.executor.release();
    assertEquals(List.of("open"), bench.box.verbs(), "a take-over is under way");

    run("erin");
    Actor.run(TemplateBench.admin("ada"), () -> jobs.resume(bench.channel, "app", bench.ada));
    bench.executor.quiesce();
    assertEquals(List.of("open", "takeOver"), bench.box.verbs(), "the edit is erin's now");

    Actor.run(TemplateBench.admin("erin"), () -> jobs.resume(bench.channel, "app", bench.erin));
    bench.executor.quiesce();
    assertEquals(List.of("open", "takeOver", "resume"), bench.box.verbs());
    assertEquals(new TemplateEdit.Editing("erin", AT), bench.box.marks.getLast());
    assertTrue(bench.box.running("app"));
  }

  @Test
  void aBuildIsAskedOfTheBoxAsItsBuilderAndOneThatCannotBeginIsRecordedAsEndedAtOnce() {
    bench.box.hold(bench.definition("app"), null);
    var asked =
        new EnvironmentStore.Build("ada", AT, 0, 1, List.of("a"), List.of(), null, null, null);
    notes.builds("app", asked);

    Actor.run(TemplateBench.admin("ada"), () -> jobs.build("app", "ada", AT));
    bench.executor.quiesce();

    assertEquals(List.of(new FakeTemplates.Call("build", "app", "ada", List.of())), calls());
    assertEquals(Optional.empty(), notes.building("app"), "its record says it from here");
    assertEquals("building", bench.told().getLast().get("state"));

    var failure = Remedied.state("ada has no token for github.com.", Remedy.of("Add one."));
    bench.box.failure = failure;
    notes.builds("app", asked);
    Actor.run(TemplateBench.admin("ada"), () -> jobs.build("app", "ada", AT));
    bench.executor.quiesce();

    assertEquals(
        new FakeTemplates.Call("neverBegan", "app", "ada", List.of("ada", AT, failure)),
        calls().getLast());
    assertEquals(Optional.empty(), notes.building("app"));
    assertEquals("failed", bench.told().getLast().get("state"));
  }

  @Test
  void aRestartRunsAgainEachVerbItCutAsTheBoxAndNoOther() {
    cut("ada", new Ask.Open());
    jobs().recover(List.of(new EnvironmentStore.Linked(bench.channel, "app")));
    bench.executor.quiesce();
    assertEquals(new FakeTemplates.Call("open", "app", "sail", List.of("ada")), calls().getLast());
    assertEquals(Optional.of(edit(bench.ada, AT, Phase.OPEN)), bench.held());

    var asked = calls();
    jobs().recover(List.of(new EnvironmentStore.Linked(bench.channel, "app")));
    bench.executor.quiesce();
    assertEquals(asked, calls(), "an edit that is open waits on nothing");

    cut("erin", new Ask.TakeOver(bench.ada));
    jobs().recover(List.of());
    bench.executor.quiesce();
    assertEquals(asked, calls(), "an edit of a channel with no Environment now is left");
    jobs().recover(List.of(new EnvironmentStore.Linked(bench.channel, "app")));
    bench.executor.quiesce();
    assertEquals(
        new FakeTemplates.Call("takeOver", "app", "sail", List.of("erin", AT)), calls().getLast());
    assertEquals(Optional.of(edit(bench.erin, AT, Phase.OPEN)), bench.held());

    cut("erin", new Ask.Save("Added jq."));
    jobs().recover(List.of(new EnvironmentStore.Linked(bench.channel, "app")));
    bench.executor.quiesce();
    assertEquals(
        new FakeTemplates.Call("save", "app", "sail", List.of("erin", "Added jq.")),
        calls().getLast());
    assertEquals(Optional.empty(), bench.held());

    bench.opened("ada");
    cut("ada", new Ask.Discard());
    jobs().recover(List.of(new EnvironmentStore.Linked(bench.channel, "app")));
    bench.executor.quiesce();
    assertEquals(new FakeTemplates.Call("discard", "app", "sail", List.of()), calls().getLast());
    assertEquals(Optional.empty(), bench.held());
  }

  @Test
  void aResumeStartsTheTemplateAndOneThatFailsIsLeftForTheTerminalHost() {
    bench.opened("ada");
    bench.box.runs("app", false);

    Actor.run(TemplateBench.admin("ada"), () -> jobs.resume(bench.channel, "app", bench.ada));
    bench.executor.quiesce();

    assertEquals(new FakeTemplates.Call("resume", "app", "ada", List.of()), calls().getLast());
    assertTrue(bench.box.running("app"));

    bench.box.runs("app", false);
    bench.box.failure = new IOException("incus: start failed");
    Actor.run(TemplateBench.admin("ada"), () -> jobs.resume(bench.channel, "app", bench.ada));
    bench.executor.quiesce();

    assertEquals(Optional.empty(), notes.failure("app"), "a resume is no verb of the wire");
    assertEquals(Optional.of(edit(bench.ada, AT, Phase.OPEN)), bench.held());
  }

  private TemplateJobs jobs() {
    return new TemplateJobs(
        bench.environments,
        new TemplateEdits(bench.db),
        bench.box,
        notes,
        tending(),
        bench.executor,
        bench.clock);
  }

  private TemplateTending tending() {
    return new TemplateTending(
        bench.environments,
        new TemplateEdits(bench.db),
        new TemplateTypists(bench.db),
        bench.box,
        bench.clock);
  }

  /**
   * The edit open on the box is discarded there and {@code handle} opens another, a minute later,
   * as the command line does: answers the mark of the one open now.
   */
  private TemplateEdit.Editing replacedOnTheBoxBy(String handle) {
    bench.box.discardedOnTheBox("app");
    var since = AT.plusSeconds(60);
    bench.box.editedOnTheBox("app", handle, since);
    return new TemplateEdit.Editing(handle, since);
  }

  /** {@code handle} asks {@code ask}, and the server stops before the box runs it. */
  private void cut(String handle, Ask ask) {
    bench.cut(() -> bench.edit(handle, ask));
  }

  /** Runs the verb the edit waits on, carried as {@code handle}. */
  private void run(String handle) {
    Actor.run(TemplateBench.admin(handle), () -> jobs.run(bench.channel, "app"));
    bench.executor.quiesce();
  }

  private List<FakeTemplates.Call> calls() {
    return List.copyOf(bench.box.calls);
  }

  /** An idle edit of {@code editor}'s since {@code since}, which the box holds under that mark. */
  private Edit edit(String editor, Instant since, Phase phase) {
    return edit(editor, since, phase, new Mark(handleOf(editor), since));
  }

  private Edit edit(String editor, Instant since, Phase phase, Mark mark) {
    return new Edit(bench.channel, editor, since, phase, null, null, null, null, mark);
  }

  private String handleOf(String editor) {
    return bench.stores.fdes().byId(editor).orElseThrow().handle();
  }
}
