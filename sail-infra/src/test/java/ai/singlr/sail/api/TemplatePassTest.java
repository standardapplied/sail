/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.TemplateEdits;
import ai.singlr.sail.store.TemplateEdits.Ask;
import ai.singlr.sail.store.TemplateEdits.Phase;
import java.io.IOException;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * The pass holds each channel's edit to what the box says (wire 4l): an edit opened, saved or
 * discarded with the command line is adopted or closed, one a verb runs on is left alone, a
 * template that stopped under an open edit is said stopped, and one left alone for two hours is
 * stopped by the pass itself (rule 18) until its editor opens its terminal.
 */
class TemplatePassTest {

  private static final String AT = "2026-12-12T10:00:00.000Z";

  private TemplateBench bench;

  @BeforeEach
  void setUp() {
    bench = new TemplateBench("v1");
    bench.environments.pass();
  }

  @AfterEach
  void tearDown() {
    bench.close();
  }

  @Test
  void anEditOpenedOnTheBoxIsAdoptedAndOneDiscardedThereIsClosed() {
    bench.box.editedOnTheBox("app", "erin", TemplateBench.AT.minusSeconds(5));

    bench.environments.pass();

    assertEquals(
        Map.of("by", bench.erin, "since", "2026-12-12T09:59:55.000Z", "phase", "open"),
        bench.told().getLast().get("editing"));
    assertEquals(bench.erin, bench.held().orElseThrow().editor());

    bench.box.discardedOnTheBox("app");
    bench.environments.pass();

    assertFalse(bench.told().getLast().containsKey("editing"));
    assertEquals(Optional.empty(), bench.held());
  }

  @Test
  void anEditOpenedOnTheBoxBySomeoneTheRosterLacksIsSails() {
    bench.box.editedOnTheBox("app", "ghost", TemplateBench.AT);

    bench.environments.pass();

    assertEquals(
        Map.of("by", "sail", "since", AT, "phase", "open"), bench.told().getLast().get("editing"));
  }

  @Test
  void anEditTheBoxHasNotOpenedYetIsNotClosedByAPassThatSeesNoneOnTheBox() {
    bench.executor.hold();
    bench.edit("ada", new Ask.Open());

    bench.environments.pass();

    assertEquals(Phase.OPENING, bench.held().orElseThrow().phase());
    bench.executor.release();
    assertEquals(Phase.OPEN, bench.held().orElseThrow().phase());
  }

  @Test
  void aTemplateThatStoppedUnderAnOpenEditIsSaidStoppedWithNoLeftAtThenOpenAgain() {
    bench.opened("ada");
    bench.box.runs("app", false);

    bench.environments.pass();

    assertEquals(
        Map.of("by", bench.ada, "since", AT, "phase", "stopped"),
        bench.told().getLast().get("editing"));
    bench.box.runs("app", true);
    bench.environments.pass();
    assertEquals(
        Map.of("by", bench.ada, "since", AT, "phase", "open"),
        bench.told().getLast().get("editing"));
  }

  /**
   * An editor removed from the channel may no longer type in its template: the pass stops it, which
   * ends every session in it; the edit stays open, reads stopped with no left_at (rule 18 did not
   * stop it), and another admin takes it over.
   */
  @Test
  void thePassStopsATemplateWhoseEditorWasRemovedFromTheChannelAndItsEditStaysOpenToTakeOver() {
    bench.opened("erin");
    bench.stores.channels().removeMember(bench.ada, bench.channel, bench.erin);

    bench.environments.pass();

    assertEquals(
        new FakeTemplates.Call("rest", "app", "sail", List.of()), bench.box.calls.getLast());
    assertEquals(
        Map.of("by", bench.erin, "since", AT, "phase", "stopped"),
        bench.told().getLast().get("editing"));
    assertEquals(Phase.OPEN, bench.held().orElseThrow().phase());
    bench.environments.pass();
    assertEquals(List.of("open", "rest"), bench.box.verbs(), "stopped once");

    bench.edit("ada", new Ask.TakeOver(bench.erin));
    bench.executor.quiesce();

    assertEquals(bench.ada, bench.held().orElseThrow().editor());
    assertEquals(List.of("open", "rest", "takeOver"), bench.box.verbs());
  }

  /** A removal from a channel stops its editor's template at once, with no pass. */
  @Test
  void aRemovalFromTheChannelStopsItsEditorsTemplateAtOnceAndNoOthers() {
    var web = bench.channelOf("web");
    bench.box.hold(bench.definition("web"), "v1");
    bench.environments.pass();
    bench.opened("erin");
    Actor.run(
        TemplateBench.admin("ada"), () -> bench.environments.edit(bench.ada, web, new Ask.Open()));
    bench.executor.quiesce();
    bench.stores.channels().removeMember(bench.ada, bench.channel, bench.erin);

    bench.environments.membersChanged();
    bench.executor.quiesce();

    assertEquals(
        List.of(
            new FakeTemplates.Call("open", "app", "erin", List.of("erin")),
            new FakeTemplates.Call("open", "web", "ada", List.of("ada")),
            new FakeTemplates.Call("rest", "app", "sail", List.of())),
        bench.box.calls);
    assertFalse(bench.box.running("app"));
    assertTrue(bench.box.running("web"), "ada types in hers still");
    assertEquals(
        Map.of("by", bench.erin, "since", AT, "phase", "stopped"),
        bench.told().getLast().get("editing"));
  }

  @Test
  void thePassStopsATemplateWhoseEditorIsNoAdminAnyMoreOrMayNoLongerActOnTheBox() {
    bench.opened("erin");
    bench.stores.fdes().update("erin", null, null, "member");

    bench.environments.pass();

    assertEquals(List.of("open", "rest"), bench.box.verbs(), "no longer an admin");
    bench.stores.fdes().update("erin", null, null, "admin");
    bench.ticketed("erin");
    bench.executor.quiesce();
    assertEquals(List.of("open", "rest", "resume"), bench.box.verbs());

    bench.stores.fdes().disableUnlisted(List.of("ada", "bob"), "ada");
    bench.environments.pass();

    assertEquals(List.of("open", "rest", "resume", "rest"), bench.box.verbs(), "deactivated");
    assertEquals(null, bench.held().orElseThrow().restedAt(), "it was not left alone");
  }

  /**
   * An editor's standing changed in the moment between the pass's look and its turn at the
   * project's lock (she is an admin again): decided again there, the template is not stopped.
   */
  @Test
  void anEditorWhoTypesAgainByTheTimeTheStopIsDecidedIsNotStopped() {
    bench.opened("erin");
    bench.stores.fdes().update("erin", null, null, "member");
    var looks = new AtomicInteger();
    var roster = bench.box.acting;
    bench.box.acting =
        handle -> {
          var acts = roster.apply(handle);
          if (looks.incrementAndGet() == 1) {
            bench.stores.fdes().update("erin", null, null, "admin");
          }
          return acts;
        };

    bench.environments.pass();

    assertEquals(List.of("open"), bench.box.verbs());
  }

  /**
   * The template's instance deleted from the box under an open edit: no verb of the edit can end
   * any more, so the pass closes it and says so, in words for those who build and edit, once two
   * reads in a row say it is gone, the second under the template's lock.
   */
  @Test
  void anOpenEditWhoseTemplateIsGoneFromTheBoxIsClosedByThePassAndSaidInWords() {
    bench.opened("ada");
    bench.box.lost("app");
    bench.environments.pass();
    assertEquals(Phase.OPEN, bench.held().orElseThrow().phase(), "one read is no word of it");
    bench.clock.advance(Duration.ofSeconds(30));

    bench.environments.pass();

    assertEquals(Optional.empty(), bench.held());
    var failed = Map.of("verb", "edit", "by", bench.ada, "at", "2026-12-12T10:00:30.000Z");
    assertEquals(
        Map.of("state", "missing", "stale", false, "failed", failed), bench.told().getLast());
    var own = new LinkedHashMap<String, Object>(failed);
    own.put(
        "reason",
        "The template this edit was open on is gone from the box, so the edit is closed. Build the"
            + " template again.");
    assertEquals(own, bench.read("erin").get("failed"));
  }

  @Test
  void anEditOfNobodysWhoseTemplateIsGoneIsClosedAsSails() {
    bench.box.editedOnTheBox("app", "ghost", TemplateBench.AT);
    bench.environments.pass();
    bench.box.lost("app");

    bench.environments.pass();
    bench.environments.pass();

    assertEquals(Optional.empty(), bench.held());
    assertEquals(
        Map.of("verb", "edit", "by", "sail", "at", AT), bench.told().getLast().get("failed"));
  }

  /**
   * Incus lists an instance another change holds with none of its keys, which reads as no template:
   * one such read, or two whose second the template's lock does not confirm, closes no edit and
   * says nothing failed.
   */
  @Test
  void aTemplateReadOnceWithNoneOfItsKeysClosesNoEdit() {
    bench.opened("ada");
    var edit = bench.held().orElseThrow();
    bench.box.unlisted.add("app");
    bench.environments.pass();
    bench.box.unlisted.clear();
    bench.environments.pass();
    bench.box.unlisted.add("app");
    bench.environments.pass();
    bench.environments.pass();

    assertEquals(Optional.of(edit), bench.held());
    assertEquals(
        List.of(),
        bench.told().stream().filter(told -> told.containsKey("failed")).toList(),
        "nothing is said to have failed");
    assertEquals(null, bench.read("ada").get("failed"));
  }

  /**
   * A second read the template's lock cannot confirm (the box does not answer, or the pass is
   * interrupted) closes nothing; the next read that can, does.
   */
  @Test
  void aGoneTemplateTheLockCannotConfirmIsLeftForALaterRead() {
    bench.opened("ada");
    bench.box.lost("app");
    bench.environments.pass();

    bench.box.unseen = new IOException("Incus does not answer");
    bench.environments.pass();
    assertEquals(Phase.OPEN, bench.held().orElseThrow().phase(), "the box could not say");
    bench.box.unseen = new InterruptedException();
    bench.environments.pass();
    assertTrue(Thread.interrupted(), "the interrupt is kept");
    assertEquals(Phase.OPEN, bench.held().orElseThrow().phase(), "the pass was interrupted");

    bench.box.unseen = null;
    bench.environments.pass();
    assertEquals(Optional.empty(), bench.held());
  }

  /**
   * The box holds another edit open than the row's (closed and opened again with the command line
   * between two passes, or a take-over the box did whose end could not be written): once two reads
   * say so, the second under the template's lock, the row closes and the box's edit is adopted as
   * its opener's, so rules 18 and 27 act on the edit that is there.
   */
  @Test
  void anEditTheBoxHoldsInPlaceOfTheRowsIsAdoptedOnceTwoReadsSaySo() {
    bench.opened("ada");
    bench.box.discardedOnTheBox("app");
    bench.box.editedOnTheBox("app", "erin", TemplateBench.AT.plusSeconds(5));

    bench.environments.pass();
    assertEquals(bench.ada, bench.held().orElseThrow().editor(), "one read is no word of it");

    bench.environments.pass();
    var adopted = bench.held().orElseThrow();
    assertEquals(
        List.of(
            bench.erin,
            Phase.OPEN,
            new TemplateEdits.Mark("erin", TemplateBench.AT.plusSeconds(5))),
        List.of(adopted.editor(), adopted.phase(), adopted.mark()));
    assertEquals(
        List.of(), bench.told().stream().filter(told -> told.containsKey("failed")).toList());
  }

  /**
   * A pass does not wait behind a verb: while a project's lock is held (its save runs, say) its
   * edit is not held to the box by the pass, which goes on; the verb reads and tells when it ends,
   * and the next pass finds the lock free.
   */
  @Test
  void aPassDoesNotWaitBehindAVerbAndLeavesItsProjectForTheNext() throws Exception {
    bench.box.editedOnTheBox("app", "erin", TemplateBench.AT);
    var holding = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var verb =
        Thread.ofVirtual()
            .start(
                () ->
                    bench.environments.settledIfFree(
                        "app",
                        () -> {
                          holding.countDown();
                          try {
                            release.await(10, TimeUnit.SECONDS);
                          } catch (InterruptedException interrupted) {
                            Thread.currentThread().interrupt();
                          }
                        }));
    assertTrue(holding.await(10, TimeUnit.SECONDS));
    var adopted = bench.held();

    bench.environments.pass();
    var afterThePass = bench.held();
    release.countDown();
    verb.join();

    assertEquals(
        List.of(Optional.empty(), Optional.empty()),
        List.of(adopted, afterThePass),
        "the pass came back while the lock was held, and adopted nothing");
    assertEquals(bench.erin, bench.held().orElseThrow().editor(), "the verb's own read did");
  }

  /**
   * A verb that failed and whose end could not be written (the store refused the write) is said
   * failed all the same, its channel told, and it is run again by the next pass, as a restart runs
   * a verb it cut: here the save then succeeds, and is no longer said to have failed.
   */
  @Test
  void aVerbWhoseEndCouldNotBeWrittenIsSaidFailedAndRunAgainByTheNextPass() {
    bench.opened("ada");
    bench.box.failure = new IOException("incus: stop failed");
    bench.db.execute(
        "CREATE TRIGGER no_settle BEFORE UPDATE ON template_edits WHEN OLD.phase = 'saving'"
            + " BEGIN SELECT RAISE(ABORT, 'the disk is full'); END");

    bench.edit("ada", new Ask.Save("Added jq."));
    bench.executor.quiesce();

    assertEquals(Phase.SAVING, bench.held().orElseThrow().phase(), "nothing could be written");
    var told = bench.told().getLast();
    assertEquals(
        List.of("saving", Map.of("verb", "save", "by", bench.ada, "at", AT)),
        List.of(((Map<?, ?>) told.get("editing")).get("phase"), told.get("failed")));

    bench.db.execute("DROP TRIGGER no_settle");
    bench.box.failure = null;
    bench.environments.pass();
    bench.executor.quiesce();

    assertEquals(
        new FakeTemplates.Call("save", "app", "sail", List.of("ada", "Added jq.")),
        bench.box.calls.getLast());
    assertEquals(Optional.empty(), bench.held());
    assertEquals(
        List.of("v2", false, false),
        List.of(
            bench.told().getLast().get("version"),
            bench.told().getLast().containsKey("editing"),
            bench.told().getLast().containsKey("failed")));
  }

  /**
   * Rule 18 end to end: the pass stops a template nothing ran in for two hours and says when; its
   * editor's ticket starts it again, and it is no longer said left.
   */
  @Test
  void thePassStopsATemplateLeftAloneAndItsEditorsTicketStartsItAgain() {
    bench.opened("ada");
    bench.clock.advance(TemplateTending.LEFT_ALONE.minus(Duration.ofSeconds(30)));
    bench.environments.pass();
    assertEquals(List.of("open"), bench.box.verbs());

    bench.clock.advance(Duration.ofSeconds(30));
    bench.environments.pass();

    var left = new LinkedHashMap<String, Object>();
    left.put("by", bench.ada);
    left.put("since", AT);
    left.put("phase", "stopped");
    left.put("left_at", "2026-12-12T12:00:00.000Z");
    assertEquals(left, bench.told().getLast().get("editing"));
    assertEquals(
        new FakeTemplates.Call("rest", "app", "sail", List.of()), bench.box.calls.getLast());

    bench.ticketed("ada");
    bench.executor.quiesce();

    assertEquals(
        new FakeTemplates.Call("resume", "app", "ada", List.of()), bench.box.calls.getLast());
    assertEquals(
        Map.of("by", bench.ada, "since", AT, "phase", "open"),
        bench.told().getLast().get("editing"));
    assertEquals(null, bench.held().orElseThrow().restedAt());
  }
}
