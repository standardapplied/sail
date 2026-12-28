/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.store.TemplateEdits.Ask;
import ai.singlr.sail.store.TemplateEdits.Edit;
import ai.singlr.sail.store.TemplateEdits.Mark;
import ai.singlr.sail.store.TemplateEdits.Phase;
import ai.singlr.sail.store.TemplateEdits.Reconciled;
import ai.singlr.sail.store.TemplateEdits.Seen;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * The edit session of a channel's template as stored (V5a2, rule 17): one editor at a time, each
 * verb refused in its own words, a take-over decided once, what the box did settled only from the
 * phase it was asked in, the row held to what the box says, and who the terminal host lets in (rule
 * 27).
 */
class TemplateEditsTest extends EnvironmentWorld {

  private static final Instant LATER = AT.plus(Duration.ofMinutes(5));
  private static final Map<Phase, String> BUSY =
      Map.of(
          Phase.OPENING, "This edit is being opened.",
          Phase.SAVING, "This edit is being saved.",
          Phase.DISCARDING, "This edit is being discarded.",
          Phase.TAKING_OVER, "This edit is being taken over.");

  private static final Mark ADAS = new Mark("ada", AT);

  private TemplateEdits edits;
  private String erin;

  @BeforeEach
  void setUp() {
    edits = new TemplateEdits(db);
    erin = fdes.add("erin", "Erin", "erin@example.com", "admin").id();
    channels.addMember(ada, app, erin);
  }

  @Test
  void anEditIsOpenedByOnePersonAndTheirOwnAskAgainBeginsNothingInAnyPhase() {
    assertEquals(Optional.empty(), edits.find("app"));

    assertTrue(ask(ada, new Ask.Open(), AT));

    assertEquals(
        Optional.of(new Edit("app", app, ada, AT, Phase.OPENING, null, null, null, null, null)),
        held());
    assertFalse(ask(ada, new Ask.Open(), LATER), "their own edit is being opened already");
    assertTrue(edits.opened("app", ADAS));
    assertFalse(ask(ada, new Ask.Open(), LATER), "their own edit is open already");
    assertEquals(
        Optional.of(new Edit("app", app, ada, AT, Phase.OPEN, null, null, null, null, ADAS)),
        held());
    assertEquals(
        "Someone else is editing this channel's template: take it over to edit it.",
        conflict(erin, new Ask.Open()));
    assertEquals(List.of(held().orElseThrow()), edits.all());
  }

  @Test
  void aSaveAndADiscardAreTheEditorsAloneOfAnEditThatIsOpenAndIdle() {
    for (Ask verb : List.of(new Ask.Save("Added jq."), new Ask.Discard())) {
      assertEquals("This channel's template has no edit open.", conflict(ada, verb));
      open(ada);
      assertEquals(
          "Only the person who opened this edit saves or discards it: take it over first.",
          assertThrows(MessagingRefusedException.class, () -> ask(erin, verb, LATER)).getMessage());
      assertEquals(Phase.OPEN, held().orElseThrow().phase(), "a refused verb writes nothing");

      assertTrue(ask(ada, verb, LATER));

      var saving = verb instanceof Ask.Save;
      assertEquals(
          Optional.of(
              new Edit(
                  "app",
                  app,
                  ada,
                  AT,
                  saving ? Phase.SAVING : Phase.DISCARDING,
                  saving ? "Added jq." : null,
                  null,
                  null,
                  null,
                  ADAS)),
          held());
      assertTrue(edits.closed("app", saving ? Phase.SAVING : Phase.DISCARDING));
    }
  }

  @Test
  void everyVerbOfAnEditTheBoxIsBusyWithIsRefusedInThatPhasesWords() {
    for (var phase : BUSY.keySet()) {
      open(ada);
      db.execute("UPDATE template_edits SET phase = ?2 WHERE project = ?1", "app", phase.wire());

      assertEquals(BUSY.get(phase), conflict(ada, new Ask.Save("A note.")), phase.wire());
      assertEquals(BUSY.get(phase), conflict(ada, new Ask.Discard()), phase.wire());
      assertEquals(BUSY.get(phase), conflict(erin, new Ask.TakeOver(ada)), phase.wire());
      assertEquals(
          BUSY.get(phase),
          assertThrows(MessagingConflictException.class, () -> edits.typedBy("app", ada))
              .getMessage(),
          phase.wire());
      assertEquals(phase, held().orElseThrow().phase());
      assertTrue(edits.closed("app", phase));
    }
  }

  @Test
  void aTakeOverNamesWhomItTakesTheEditFromAndGivesItToItsTakerFromNow() {
    assertEquals(
        "This channel's template has no edit open.", conflict(erin, new Ask.TakeOver(ada)));
    open(ada);
    assertTrue(edits.rested("app", AT));
    assertEquals("You hold this edit already.", conflict(ada, new Ask.TakeOver(ada)));
    assertEquals(
        "This edit changed hands since you read it: read the Environment again.",
        conflict(erin, new Ask.TakeOver(carol)));

    assertTrue(ask(erin, new Ask.TakeOver(ada), LATER));

    assertEquals(
        Optional.of(
            new Edit("app", app, erin, LATER, Phase.TAKING_OVER, null, ada, AT, null, ADAS)),
        held());
  }

  /**
   * Two admins who both read Ada as the editor take her edit over: each ask is one transaction, so
   * the second finds the edit no longer hers and is refused, and it is refused as busy when it
   * names the one who took it.
   */
  @Test
  void ofTwoTakeOversThatRaceTheSecondIsRefused() {
    var finn = fdes.add("finn", "Finn", "finn@example.com", "admin").id();
    open(ada);

    assertTrue(ask(erin, new Ask.TakeOver(ada), LATER));

    assertEquals(
        "This edit changed hands since you read it: read the Environment again.",
        conflict(finn, new Ask.TakeOver(ada)));
    assertEquals("This edit is being taken over.", conflict(finn, new Ask.TakeOver(erin)));
    assertEquals(erin, held().orElseThrow().editor());
    assertTrue(edits.tookOver("app", new Mark("erin", LATER)));
    assertEquals(
        Optional.of(
            new Edit(
                "app",
                app,
                erin,
                LATER,
                Phase.OPEN,
                null,
                null,
                null,
                null,
                new Mark("erin", LATER))),
        held(),
        "the box holds it under its new editor's mark from here");
  }

  @Test
  void aTakeOverThatFailedGivesTheEditBackToWhomItWasTakenFromSinceWhenItWas() {
    open(ada);
    ask(erin, new Ask.TakeOver(ada), LATER);

    assertTrue(edits.handedBack("app"));

    assertEquals(
        Optional.of(new Edit("app", app, ada, AT, Phase.OPEN, null, null, null, null, ADAS)),
        held());
  }

  @Test
  void anEditOfSomeoneTheRosterLacksIsTakenOverFromSail() {
    assertTrue(edits.reconcile("app", Seen.marked("ghost", AT, true, true)).changed());
    assertEquals(
        "This edit changed hands since you read it: read the Environment again.",
        conflict(erin, new Ask.TakeOver(ada)));

    assertTrue(ask(erin, new Ask.TakeOver(EnvironmentObjects.SAIL), LATER));

    assertEquals(
        Optional.of(
            new Edit(
                "app",
                app,
                erin,
                LATER,
                Phase.TAKING_OVER,
                null,
                null,
                AT,
                null,
                new Mark("ghost", AT))),
        held());
  }

  /**
   * What the box did settles the row only from the phase it was asked in: a verb that ended twice,
   * or after another began, changes nothing.
   */
  @Test
  void aSettleInAnotherPhaseThanItsOwnChangesNothing() {
    open(ada);
    var open = held();

    assertFalse(edits.opened("app", ADAS));
    assertFalse(edits.reopened("app", Phase.SAVING));
    assertFalse(edits.reopened("app", Phase.DISCARDING));
    assertFalse(edits.closed("app", Phase.SAVING));
    assertFalse(edits.closed("app", Phase.OPENING));
    assertFalse(edits.tookOver("app", ADAS));
    assertFalse(edits.handedBack("app"));
    assertFalse(
        edits.adopted("app", erin, new Mark("erin", LATER)),
        "an edit the server holds is not adopted over");
    assertEquals(open, held());

    ask(ada, new Ask.Save("Added jq."), LATER);
    assertFalse(edits.rested("app", LATER), "a template a verb runs on is not said left alone");
    assertFalse(edits.closed("app", Phase.OPEN));
    assertTrue(edits.reopened("app", Phase.SAVING));
    assertEquals(open, held(), "a save that failed leaves the edit open, its note forgotten");
    assertFalse(edits.reopened("app", Phase.SAVING), "a verb that ended twice");
  }

  @Test
  void theTerminalIsTheEditorsAloneOfAnOpenEdit() {
    assertEquals(
        "This channel's template has no edit open: Edit opens one.",
        assertThrows(MessagingConflictException.class, () -> edits.typedBy("app", ada))
            .getMessage());
    open(ada);

    assertEquals(held().orElseThrow(), edits.typedBy("app", ada));
    assertEquals(
        "Only the person editing this template opens its terminal.",
        assertThrows(MessagingRefusedException.class, () -> edits.typedBy("app", erin))
            .getMessage());
  }

  @Test
  void anEditOpenedOnTheBoxIsAdoptedAsItsOpenersOrAsNobodysTheRosterHolds() {
    assertFalse(
        edits.reconcile("app", Seen.unmarked(true, false)).changed(), "no edit there, none here");

    assertEquals(
        new Reconciled(true, Optional.empty()),
        edits.reconcile("app", Seen.marked("erin", AT, true, true)));

    assertEquals(
        Optional.of(
            new Edit(
                "app", null, erin, AT, Phase.OPEN, null, null, null, null, new Mark("erin", AT))),
        held(),
        "under the mark the box holds it by");
    assertFalse(
        edits.reconcile("app", Seen.marked("erin", AT, true, true)).changed(), "held already");
    assertTrue(edits.closed("app", Phase.OPEN));
    assertTrue(edits.reconcile("app", Seen.marked("ghost", LATER, true, false)).changed());
    assertEquals(
        Optional.of(
            new Edit(
                "app",
                null,
                null,
                LATER,
                Phase.OPEN,
                null,
                null,
                null,
                null,
                new Mark("ghost", LATER))),
        held());
    assertFalse(held().orElseThrow().by(ada), "nobody the roster holds is its editor");
  }

  @Test
  void anIdleEditTheBoxClosedIsClosedOnlyWhenAVersionIsCurrent() {
    open(ada);

    assertEquals(
        new Reconciled(false, Optional.empty()),
        edits.reconcile("app", Seen.unmarked(false, false)),
        "a template there with no version and no mark is a save that was cut: its edit stays");
    assertTrue(held().isPresent());
    assertEquals(
        new Reconciled(true, Optional.empty()), edits.reconcile("app", Seen.unmarked(true, false)));
    assertEquals(Optional.empty(), held());
  }

  /**
   * The template's instance deleted under an open edit: nothing of it can be saved, discarded or
   * taken over any more, so the idle edit is closed and answered, for its channel to be told.
   */
  @Test
  void anIdleEditWhoseTemplateIsGoneFromTheBoxIsClosedAndAnswered() {
    assertEquals(
        new Reconciled(false, Optional.empty()),
        edits.reconcile("app", Seen.gone()),
        "no edit here, and no template there");
    open(ada);
    var open = held();

    assertEquals(new Reconciled(true, open), edits.reconcile("app", Seen.gone()));

    assertEquals(Optional.empty(), held());
  }

  @Test
  void anEditAVerbRunsOnIsNotClosedForATemplateGoneFromTheBox() {
    for (var phase : BUSY.keySet()) {
      open(ada);
      db.execute("UPDATE template_edits SET phase = ?2 WHERE project = ?1", "app", phase.wire());

      assertEquals(
          new Reconciled(false, Optional.empty()),
          edits.reconcile("app", Seen.gone()),
          phase.wire() + ": its verb finds the template gone and settles it");

      assertEquals(phase, held().orElseThrow().phase());
      assertTrue(edits.closed("app", phase));
    }
  }

  @Test
  void anEditHeldFromAnotherIsAnyoneElsesOrOneOfSomeoneTheRosterDoesNotHoldInAnyPhase() {
    assertFalse(edits.heldFromAnother("app", "erin"), "no edit is held");
    ask(erin, new Ask.Open(), AT);

    assertFalse(edits.heldFromAnother("app", "erin"), "hers, while it is being opened too");
    assertTrue(edits.heldFromAnother("app", "ada"), "not ada's");
    assertFalse(edits.heldFromAnother("bare", "ada"), "another project's template");
    assertTrue(edits.closed("app", Phase.OPENING));
    assertTrue(edits.reconcile("app", Seen.marked("ghost", AT, true, true)).changed());
    assertTrue(edits.heldFromAnother("app", "ada"), "nobody the roster holds edits it");
    assertTrue(edits.heldFromAnother("app", "ghost"), "not even one who calls themselves so");
  }

  @Test
  void anEditAVerbRunsOnIsNeverClosedByWhatTheBoxSays() {
    for (var phase : BUSY.keySet()) {
      open(ada);
      db.execute("UPDATE template_edits SET phase = ?2 WHERE project = ?1", "app", phase.wire());

      assertFalse(edits.reconcile("app", Seen.unmarked(true, true)).changed(), phase.wire());

      assertEquals(phase, held().orElseThrow().phase());
      assertTrue(edits.closed("app", phase));
    }
  }

  @Test
  void anEditLeftAloneIsNoLongerSoOnceItsTemplateIsSeenRunning() {
    open(ada);
    assertTrue(edits.rested("app", LATER));
    assertFalse(edits.rested("app", LATER), "said already");
    assertEquals(LATER, held().orElseThrow().restedAt());

    assertFalse(
        edits.reconcile("app", Seen.marked("ada", AT, true, false)).changed(),
        "it is stopped still");
    assertEquals(LATER, held().orElseThrow().restedAt());
    assertTrue(edits.reconcile("app", Seen.marked("ada", AT, true, true)).changed());

    assertEquals(
        Optional.of(new Edit("app", app, ada, AT, Phase.OPEN, null, null, null, null, ADAS)),
        held());
    assertFalse(
        edits.reconcile("app", Seen.marked("ada", AT, true, true)).changed(),
        "nothing more to clear");
  }

  @Test
  void aPersonsHandleIsReadFromTheRosterAndAPhaseSaysItsVerb() {
    assertEquals(Optional.of("ada"), edits.handleOf(ada));
    assertEquals(Optional.empty(), edits.handleOf("nobody"));
    assertEquals(
        List.of("edit", "", "save", "discard", "take_over"),
        List.of(Phase.values()).stream().map(Phase::verb).toList());
    assertEquals(
        List.of("opening", "open", "saving", "discarding", "taking_over"),
        List.of(Phase.values()).stream().map(Phase::wire).toList());
  }

  @Test
  void aChannelDeletedDetachesEditAndProjectDeletedTakesItsEditWithIt() {
    open(ada);

    db.execute("DELETE FROM channels WHERE id = ?1", app);
    assertEquals(1, edits.all().size());
    assertEquals(null, held().orElseThrow().channelId());

    db.execute("DELETE FROM projects WHERE name = ?1", "app");
    assertEquals(List.of(), edits.all());
  }

  /** {@code personId} opens an edit, which the box opens under their mark at {@link #AT}. */
  private void open(String personId) {
    ask(personId, new Ask.Open(), AT);
    edits.opened("app", new Mark(edits.handleOf(personId).orElseThrow(), AT));
  }

  private boolean ask(String personId, Ask ask, Instant now) {
    return db.transaction(() -> edits.ask("app", app, personId, ask, now));
  }

  private String conflict(String personId, Ask ask) {
    return assertThrows(MessagingConflictException.class, () -> ask(personId, ask, LATER))
        .getMessage();
  }

  private Optional<Edit> held() {
    return edits.find("app");
  }
}
