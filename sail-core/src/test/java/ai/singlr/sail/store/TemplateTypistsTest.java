/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.TemplateEdits.Ask;
import ai.singlr.sail.store.TemplateEdits.Mark;
import ai.singlr.sail.store.TemplateEdits.Phase;
import ai.singlr.sail.store.TemplateEdits.Seen;
import java.util.List;
import java.util.Optional;
import java.util.function.Function;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Who types in a template being edited (V5 rule 27), as the terminal host asks it of whoever asks
 * for a session there and the server asks it of an open edit's editor: its editor alone, while they
 * are an active admin and a member of the channel who has not left.
 */
class TemplateTypistsTest extends EnvironmentWorld {

  private static final Mark ERINS = new Mark("erin", AT);

  private TemplateEdits edits;
  private TemplateTypists typists;
  private String erin;

  /** Whom each person acts as: an admin by default, and whoever a test puts in their place. */
  private Function<String, Optional<Actor>> acting = handle -> Optional.of(admin(handle));

  @BeforeEach
  void setUp() {
    edits = new TemplateEdits(db);
    typists = new TemplateTypists(db);
    erin = fdes.add("erin", "Erin", "erin@example.com", "admin").id();
    channels.addMember(ada, app, erin);
  }

  @Test
  void theEditorOfAnOpenIdleEditTypesInItUnderTheMarkTheBoxHoldsItBy() {
    assertEquals(Optional.empty(), typists.typing(admin("erin"), "app"), "no edit is open");
    open();

    assertEquals(Optional.of(ERINS), typists.typing(admin("erin"), "app"));
    assertEquals(
        Optional.empty(), typists.typing(admin("ada"), "app"), "another admin is not its editor");
    assertEquals(
        Optional.empty(), typists.typing(admin("erin"), "bare"), "another project's template");
    assertEquals(
        Optional.empty(), typists.typing(admin("erin"), "nowhere"), "no project of that name");
  }

  @Test
  void nobodyTypesWhileTheBoxRunsAVerbOnTheEdit() {
    open();
    for (var phase : List.of(Phase.OPENING, Phase.SAVING, Phase.DISCARDING, Phase.TAKING_OVER)) {
      db.execute("UPDATE template_edits SET phase = ?2 WHERE project = ?1", "app", phase.wire());

      assertEquals(Optional.empty(), typists.typing(admin("erin"), "app"), phase.wire());
    }
    db.execute("UPDATE template_edits SET phase = 'open' WHERE project = ?1", "app");
    assertEquals(Optional.of(ERINS), typists.typing(admin("erin"), "app"));
  }

  /**
   * A session already running is its editor's while the box saves or discards the edit for them (a
   * save that fails leaves the edit as it was, its terminal with it), and no longer once the edit
   * is someone else's, being taken over, or closed.
   */
  @Test
  void aRunningSessionStaysItsEditorsThroughTheirOwnVerbAndNotATakeOverOrAClose() {
    assertFalse(typists.stillTyping(admin("erin"), "app"), "no edit is open");
    open();
    for (var phase : List.of(Phase.OPEN, Phase.SAVING, Phase.DISCARDING)) {
      db.execute("UPDATE template_edits SET phase = ?2 WHERE project = ?1", "app", phase.wire());

      assertTrue(typists.stillTyping(admin("erin"), "app"), phase.wire());
      assertFalse(typists.stillTyping(admin("ada"), "app"), "not another admin's: " + phase.wire());
    }
    db.execute("UPDATE template_edits SET phase = 'taking_over' WHERE project = ?1", "app");
    assertFalse(typists.stillTyping(admin("erin"), "app"), "being taken over");
    db.execute("UPDATE template_edits SET phase = 'open' WHERE project = ?1", "app");
    assertFalse(typists.stillTyping(member("erin"), "app"), "no longer an admin");
    channels.removeMember(ada, app, erin);
    assertFalse(typists.stillTyping(admin("erin"), "app"), "removed from the channel");
    channels.addMember(ada, app, erin);
    assertTrue(edits.closed("app", Phase.OPEN));
    assertFalse(typists.stillTyping(admin("erin"), "app"), "the edit closed");
  }

  @Test
  void anEditorWhoLeftTheChannelWasDisabledOrIsNoAdminAnyMoreNoLongerTypes() {
    open();
    assertFalse(typists.unseated("app", acting), "she types in it");

    assertEquals(
        Optional.empty(),
        typists.typing(member("erin"), "app"),
        "a member builds and edits no template");
    acting = handle -> Optional.of(member(handle));
    assertTrue(typists.unseated("app", acting), "no longer an admin");
    acting = handle -> Optional.empty();
    assertTrue(typists.unseated("app", acting), "no longer one who acts on this box");
    acting = handle -> Optional.of(admin(handle));
    assertFalse(typists.unseated("app", acting));

    channels.removeMember(ada, app, erin);

    assertEquals(
        Optional.empty(), typists.typing(admin("erin"), "app"), "removed from the channel");
    assertTrue(typists.unseated("app", acting));
    channels.addMember(ada, app, erin);
    assertEquals(Optional.of(ERINS), typists.typing(admin("erin"), "app"), "and a member again");
    assertFalse(typists.unseated("app", acting));

    fdes.disableUnlisted(List.of("ada", "bob", "carol"), "ada");

    assertEquals(Optional.empty(), typists.typing(admin("erin"), "app"), "disabled on the roster");
    fdes.remove(erin);
    assertTrue(typists.unseated("app", acting), "the roster no longer holds her");
  }

  /**
   * An edit opened with the command line is adopted as its opener's, who may be no member of the
   * channel: the command line's door admitted them by its own rule, so not being a member unseats
   * them from nothing, though they get no terminal from the channel either. An edit of someone the
   * roster never held has nobody to unseat.
   */
  @Test
  void anEditorWhoNeverWasAMemberOfTheChannelIsNotUnseatedForNotBeingOne() {
    var finn = fdes.add("finn", "Finn", "finn@example.com", "admin").id();
    assertFalse(typists.unseated("app", acting), "no edit, nobody to unseat");
    edits.reconcile("app", Seen.marked("finn", AT, true, true));
    assertEquals(finn, edits.find("app").orElseThrow().editor());

    assertFalse(typists.unseated("app", acting));
    assertEquals(
        Optional.of(new Mark("finn", AT)),
        typists.typing(admin("finn"), "app"),
        "direct template edit is open to its admin editor without channel membership");
    acting = handle -> Optional.of(member(handle));
    assertTrue(typists.unseated("app", acting), "but one who is no admin any more is");

    assertTrue(edits.closed("app", Phase.OPEN));
    edits.reconcile("app", Seen.marked("ghost", AT, true, true));
    assertFalse(typists.unseated("app", acting), "nobody the roster holds edits it");
  }

  private static Actor admin(String handle) {
    return person(handle, Role.ADMIN);
  }

  private void open() {
    db.transaction(() -> edits.ask("app", app, erin, new Ask.Open(), AT));
    edits.opened("app", ERINS);
  }
}
