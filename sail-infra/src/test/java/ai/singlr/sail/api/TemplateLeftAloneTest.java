/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.TemplateEdits;
import ai.singlr.sail.store.TemplateEdits.Ask;
import ai.singlr.sail.store.TemplateTypists;
import java.io.IOException;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * An edit left alone (V5 rule 18): its template is stopped once nobody was at a terminal in it for
 * {@link TemplateTending#LEFT_ALONE}, counted from when it was opened, last seen attended or this
 * server started, whichever is latest; the edit stays open and says when it was left.
 */
class TemplateLeftAloneTest {

  private static final Instant AT = TemplateBench.AT;
  private static final Duration ALMOST = TemplateTending.LEFT_ALONE.minusSeconds(1);

  private TemplateBench bench;
  private TemplateTending tending;
  private List<EnvironmentStore.Linked> projects;

  @BeforeEach
  void setUp() {
    bench = new TemplateBench("v1");
    bench.environments.pass();
    tending = tending();
    projects = new ArrayList<>(List.of(new EnvironmentStore.Linked(bench.channel, "app")));
    bench.opened("ada");
  }

  @AfterEach
  void tearDown() {
    bench.close();
  }

  @Test
  void theRuleIsTwoHours() {
    assertEquals(Duration.ofHours(2), TemplateTending.LEFT_ALONE);
  }

  @Test
  void aTemplateNothingRanInForExactlyTheTimeIsStoppedItsEditLeftOpenAndSaidLeft() {
    bench.clock.advance(ALMOST);
    tending.tend(projects);
    assertEquals(List.of("open"), bench.box.verbs(), "a second short of it, it is left running");

    bench.clock.advance(Duration.ofSeconds(1));
    tending.tend(projects);

    assertEquals(
        new FakeTemplates.Call("rest", "app", "sail", List.of()), bench.box.calls.getLast());
    var left = AT.plus(TemplateTending.LEFT_ALONE);
    assertEquals(
        new TemplateEdits.Edit(
            bench.channel,
            bench.ada,
            AT,
            TemplateEdits.Phase.OPEN,
            null,
            null,
            null,
            left,
            new TemplateEdits.Mark("ada", AT)),
        bench.held().orElseThrow());
    assertEquals(
        Map.of(
            "by",
            bench.ada,
            "since",
            "2026-12-12T10:00:00.000Z",
            "phase",
            "stopped",
            "left_at",
            "2026-12-12T12:00:00.000Z"),
        bench.told().getLast().get("editing"));

    tending.tend(projects);
    assertEquals(List.of("open", "rest"), bench.box.verbs(), "one not running is left as it is");
    assertEquals(
        List.of("app", "app", "app"),
        bench.box.looked,
        "asked on each pass it ran at and once more under the lock, and not once it is stopped");
    assertEquals(
        List.of(new TemplateEdit.Editing("ada", AT)),
        bench.box.marks,
        "the stop is asked of the edit the row stands for");
  }

  @Test
  void aTemplateSomethingRunsInIsNotStoppedAndItsTimeCountsFromWhenItWasLastSeenInUse() {
    bench.box.attended.add("app");
    bench.clock.advance(Duration.ofHours(3));
    tending.tend(projects);
    assertEquals(List.of("open"), bench.box.verbs(), "a terminal session runs in it");

    bench.box.attended.clear();
    bench.clock.advance(ALMOST);
    tending.tend(projects);
    assertEquals(List.of("open"), bench.box.verbs());

    bench.clock.advance(Duration.ofSeconds(1));
    tending.tend(projects);
    assertEquals(List.of("open", "rest"), bench.box.verbs());
    assertEquals(
        AT.plus(Duration.ofHours(5)), bench.held().orElseThrow().restedAt(), "two hours after");
  }

  /**
   * The measure is read again where the stop is decided, under the template's lock with the stop:
   * someone who came to a terminal between the pass's look and the stop keeps the template up.
   */
  @Test
  void aTemplateSomeoneCameToBeforeTheStopsTurnIsNotStopped() {
    bench.clock.advance(TemplateTending.LEFT_ALONE);
    bench.box.onLook = () -> bench.box.attended.add("app");

    tending.tend(projects);

    assertEquals(
        List.of("open", "rest"), bench.box.verbs(), "the stop's own look found them there");
    assertEquals(List.of("app", "app"), bench.box.looked);
    assertEquals(null, bench.held().orElseThrow().restedAt());
  }

  /**
   * A pass does not wait behind a verb: with the project's lock held (a save runs), the template is
   * left for the next pass, which stops it.
   */
  @Test
  void aStopWhoseProjectIsBusyWithAVerbIsLeftForTheNextPass() throws Exception {
    bench.clock.advance(TemplateTending.LEFT_ALONE);
    var holding = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var verb =
        Thread.ofVirtual()
            .start(
                () ->
                    bench.environments.settled(
                        "app",
                        () -> {
                          holding.countDown();
                          awaitQuietly(release);
                        }));
    assertTrue(holding.await(10, TimeUnit.SECONDS));

    tending.tend(projects);

    assertEquals(List.of("open"), bench.box.verbs(), "the pass came back, and stopped nothing");
    release.countDown();
    verb.join();
    tending.tend(projects);
    assertEquals(List.of("open", "rest"), bench.box.verbs());
  }

  @Test
  void aBoxThatCannotSayWhatRunsLeavesTheTemplateForTheNextPass() {
    bench.clock.advance(TemplateTending.LEFT_ALONE);
    bench.box.unseen = new IOException("incus: timed out");

    tending.tend(projects);

    assertEquals(List.of("open"), bench.box.verbs());
    bench.box.unseen = null;
    tending.tend(projects);
    assertEquals(List.of("open", "rest"), bench.box.verbs());
  }

  @Test
  void aPassInterruptedStopsAtTheTemplateItWasAskingOf() {
    var web = bench.channelOf("web");
    bench.box.hold(bench.definition("web"), "v1");
    bench.environments.pass();
    Actor.run(
        TemplateBench.admin("erin"),
        () -> bench.environments.edit(bench.erin, web, new Ask.Open()));
    bench.executor.quiesce();
    projects.add(new EnvironmentStore.Linked(web, "web"));
    bench.clock.advance(TemplateTending.LEFT_ALONE);
    bench.box.looked.clear();
    bench.box.unseen = new InterruptedException();

    tending.tend(projects);

    assertTrue(Thread.interrupted(), "the interrupt is kept for the pass's thread");
    assertEquals(1, bench.box.looked.size(), "the other template is not asked");
    assertEquals(List.of("open", "open"), bench.box.verbs());
  }

  @Test
  void aTemplateFoundStoppedAlreadyIsNotSaidLeftByTheServer() {
    bench.box.runs("app", false);
    bench.clock.advance(TemplateTending.LEFT_ALONE);

    tending.tend(projects);

    assertEquals(List.of("open", "rest"), bench.box.verbs(), "the last read said it ran");
    assertEquals(null, bench.held().orElseThrow().restedAt());
    assertEquals(
        Map.of("by", bench.ada, "since", "2026-12-12T10:00:00.000Z", "phase", "stopped"),
        bench.told().getLast().get("editing"),
        "stopped by something else: no left_at");
  }

  @Test
  void aStopThatFailsOrIsInterruptedLeavesTheEditAsItWas() {
    bench.clock.advance(TemplateTending.LEFT_ALONE);
    bench.box.failure = new IOException("incus: stop failed");

    tending.tend(projects);

    assertEquals(null, bench.held().orElseThrow().restedAt());
    bench.box.failure = new InterruptedException();
    tending.tend(projects);
    assertTrue(Thread.interrupted());
    assertEquals(null, bench.held().orElseThrow().restedAt());
    assertEquals(List.of("open", "rest", "rest"), bench.box.verbs());
  }

  @Test
  void anEditAVerbRunsOnAndOneOfAChannelNotLinkedAreNotTended() {
    bench.cut(() -> bench.edit("ada", new Ask.Discard()));
    bench.clock.advance(TemplateTending.LEFT_ALONE);

    tending.tend(projects);
    assertEquals(List.of(), bench.box.looked, "the box is discarding it");

    assertTrue(new TemplateEdits(bench.db).reopened(bench.channel, TemplateEdits.Phase.DISCARDING));
    tending.tend(List.of());
    assertEquals(List.of(), bench.box.looked, "its channel has no Environment now");
    assertEquals(List.of("open"), bench.box.verbs());
  }

  /**
   * A restart forgets when each template was last in use, so its time counts from the start: an
   * edit opened hours before is not stopped the moment the server comes up.
   */
  @Test
  void aServerStartedLaterCountsFromItsStartNotFromWhenTheEditWasOpened() {
    bench.clock.advance(Duration.ofHours(5));
    var restarted = tending();

    restarted.tend(projects);
    bench.clock.advance(ALMOST);
    restarted.tend(projects);
    assertEquals(List.of("open"), bench.box.verbs());

    bench.clock.advance(Duration.ofSeconds(1));
    restarted.tend(projects);
    assertEquals(List.of("open", "rest"), bench.box.verbs());
  }

  @Test
  void anEditTakenUpAfterTheServerStartedCountsFromWhenItWas() {
    new TemplateEdits(bench.db).closed(bench.channel, TemplateEdits.Phase.OPEN);
    bench.box.discardedOnTheBox("app");
    var since = AT.plus(Duration.ofHours(1));
    bench.box.editedOnTheBox("app", "erin", since);
    bench.environments.moved("app");
    bench.executor.quiesce();
    assertEquals(since, bench.held().orElseThrow().since(), "adopted as the box says it");

    bench.clock.advance(Duration.ofHours(1).plus(ALMOST));
    tending.tend(projects);
    assertEquals(List.of("open"), bench.box.verbs());
    bench.clock.advance(Duration.ofSeconds(1));
    tending.tend(projects);
    assertEquals(List.of("open", "rest"), bench.box.verbs());
  }

  /**
   * What was seen in use belongs to the edit it was seen in: once that edit is over, the next one
   * of the project counts from its own opening.
   */
  @Test
  void whenATemplateWasLastInUseIsForgottenWithItsEdit() {
    bench.box.attended.add("app");
    bench.clock.advance(Duration.ofHours(3));
    tending.tend(projects);
    bench.box.attended.clear();
    new TemplateEdits(bench.db).closed(bench.channel, TemplateEdits.Phase.OPEN);
    bench.box.discardedOnTheBox("app");
    tending.tend(projects);
    bench.box.editedOnTheBox("app", "erin", AT.plus(Duration.ofHours(1)));
    bench.environments.moved("app");
    bench.executor.quiesce();

    tending.tend(projects);

    assertEquals(
        List.of("open", "rest"),
        bench.box.verbs(),
        "opened two hours ago and never seen in use: the last edit's use does not keep it up");
  }

  private static void awaitQuietly(CountDownLatch latch) {
    try {
      latch.await(10, TimeUnit.SECONDS);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    }
  }

  private TemplateTending tending() {
    return new TemplateTending(
        bench.environments,
        new TemplateEdits(bench.db),
        new TemplateTypists(bench.db),
        bench.box,
        bench.clock);
  }
}
