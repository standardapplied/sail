/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;
import org.junit.jupiter.api.io.TempDir;

/**
 * An open edit handed to another editor, started again for its editor's terminal and stopped when
 * left alone (V5 rules 17, 18 and 27): each changes only whether the template runs and whose the
 * edit mark says it is, never what was changed in it, and each is refused while no edit is open.
 */
class TemplateEditHandOverTest {

  private static final Instant OPENED = Instant.parse("2026-11-17T09:00:00Z");
  private static final Instant TAKEN = Instant.parse("2026-11-17T09:15:00Z");
  private static final String NO_EDIT =
      "acme's template has no edit open. Open one first: sail project template edit acme.";

  @TempDir Path tempDir;

  @Test
  void aTakeOverStopsARunningTemplateThenMarksTheEditItsNewEditorsSinceWhenTheyTookIt()
      throws Exception {
    var shell = edited("Running");

    edit(shell).takeOver("acme", "erin", TAKEN);

    assertEquals(
        List.of(
            "incus stop acme--tmpl",
            "incus config set acme--tmpl user.sail.template.editing.by=erin"
                + " user.sail.template.editing.since=2026-11-17T09:15:00Z"
                + " user.sail.template.editing.editors=dana,erin"),
        writes(shell),
        "its first editor stays listed: a save searches the template for her tokens too");
  }

  @Test
  void aTakeOverOfAStoppedTemplateOnlyMarksIt() throws Exception {
    var shell = edited("Stopped");

    edit(shell).takeOver("acme", "erin", TAKEN);

    assertEquals(
        List.of(
            "incus config set acme--tmpl user.sail.template.editing.by=erin"
                + " user.sail.template.editing.since=2026-11-17T09:15:00Z"
                + " user.sail.template.editing.editors=dana,erin"),
        writes(shell));
  }

  /**
   * Each hand-over keeps everyone who had the edit before, in the order they entered it, and lists
   * nobody twice: the edit handed back to its opener still lists whoever held it between.
   */
  @Test
  void aTakeOverKeepsEveryEditorBeforeItAndListsNobodyTwice() throws Exception {
    var handedOn = edited("Stopped", "erin", "dana,erin");
    var handedBack = edited("Stopped", "erin", "dana,erin");

    edit(handedOn).takeOver("acme", "finn", TAKEN);
    edit(handedBack).takeOver("acme", "dana", TAKEN);

    assertEquals(
        List.of(
            "incus config set acme--tmpl user.sail.template.editing.by=finn"
                + " user.sail.template.editing.since=2026-11-17T09:15:00Z"
                + " user.sail.template.editing.editors=dana,erin,finn"),
        writes(handedOn));
    assertEquals(
        List.of(
            "incus config set acme--tmpl user.sail.template.editing.by=dana"
                + " user.sail.template.editing.since=2026-11-17T09:15:00Z"
                + " user.sail.template.editing.editors=dana,erin"),
        writes(handedBack));
  }

  /**
   * The security rule of a hand-over: dana opened the edit and may have left a token in it, erin
   * took it over and saves. The save searches the template for the tokens of both, so nothing of
   * dana's is snapshotted into the version every later computer is cloned from.
   */
  @Test
  void aSaveAfterATakeOverSearchesTheTemplateForTheTokensOfEveryEditorSinceTheEditOpened()
      throws Exception {
    var shell = edited("Running", "erin", "dana,erin");
    var asked = new ArrayList<String>();

    var saved =
        edit(shell)
            .save(
                "acme",
                "erin",
                "added jq",
                handle -> {
                  asked.add(handle);
                  return List.of("token-of-" + handle);
                });

    assertEquals("v2", saved.version());
    assertEquals(List.of("erin", "dana"), asked);
    assertEquals(List.of("token-of-erin\ntoken-of-dana\n"), shell.inputs());
  }

  /**
   * An admin the command line put back in someone's edit typed in it too: listed when they entered,
   * before the template is started for them, and searched for at the save, whoever saves.
   */
  @Test
  void someonePutBackInAnothersEditIsListedBeforeItStartsAndSearchedForAtTheSave()
      throws Exception {
    var entering = edited("Stopped");
    var again = edited("Running", "dana", "dana,finn");

    var entered = edit(entering).open("acme", "finn");
    edit(again).open("acme", "finn");
    edit(again).open("acme", "dana");

    assertEquals(new TemplateEdit.Opened(new TemplateEdit.Editing("dana", OPENED), true), entered);
    assertEquals(
        List.of(
            "incus config set acme--tmpl user.sail.template.editing.editors=dana,finn",
            "incus start acme--tmpl"),
        writes(entering));
    assertEquals(List.of(), writes(again), "one listed already, and its editor, write nothing");

    var asked = new ArrayList<String>();
    edit(again)
        .save(
            "acme",
            "dana",
            "added jq",
            handle -> {
              asked.add(handle);
              return List.of();
            });
    assertEquals(List.of("dana", "finn"), asked);
  }

  @Test
  void someoneWhoCannotBeListedIsNotPutInTheEdit() {
    var shell = edited("Stopped").onFail("incus config set acme--tmpl", "disk full");

    var failed = assertThrows(IOException.class, () -> edit(shell).open("acme", "finn"));

    assertEquals(
        "Could not list finn among the editors of acme--tmpl: disk full", failed.getMessage());
    assertFalse(shell.invocations().contains("incus start acme--tmpl"));
  }

  /**
   * A save that fails after it wrote its keys puts them back, the editors with them: the edit is
   * open as it was, and the next save searches for the same people.
   */
  @Test
  void aSaveThatFailsPutsTheEditorsBackAndADiscardClearsThem() throws Exception {
    var failing =
        edited("Stopped", "erin", "dana,erin")
            .onFail("incus snapshot create acme--tmpl v2", "disk full");
    var discarding = edited("Stopped", "erin", "dana,erin");

    assertThrows(
        IOException.class, () -> edit(failing).save("acme", "erin", "added jq", who -> List.of()));
    edit(discarding).discard("acme");

    assertEquals(
        "incus config set acme--tmpl user.sail.template.current=v1 user.sail.template.saved.by="
            + " user.sail.template.saved.at= user.sail.template.note="
            + " user.sail.template.editing.by=erin"
            + " user.sail.template.editing.since=2026-11-17T09:15:00Z"
            + " user.sail.template.editing.editors=dana,erin",
        writes(failing).getLast());
    assertEquals(
        "incus config set acme--tmpl user.sail.template.unproven= user.sail.template.editing.by="
            + " user.sail.template.editing.since= user.sail.template.editing.editors=",
        writes(discarding).getLast());
  }

  /**
   * A lane that names an edit acts on that one alone. Dana's edit was closed on the box and erin
   * opened another: a verb asked of dana's, by her mark, is refused under the template's lock and
   * nothing is written; so is one asked of dana's edit as it was at another time.
   */
  @Test
  void aVerbAskedOfAnEditThatIsNoLongerTheOneOpenIsRefusedAndChangesNothing() {
    var erins = edited("Running", "erin", "erin");
    var danas = new TemplateEdit.Editing("dana", OPENED);
    for (var mark : List.of(danas, new TemplateEdit.Editing("erin", OPENED))) {
      var only = edit(erins).only(mark);
      var asked =
          List.<Executable>of(
              () -> only.save("acme", "dana", "added jq", who -> List.of()),
              () -> only.discard("acme"),
              () -> only.takeOver("acme", "finn", TAKEN.plusSeconds(1)),
              () -> only.resume("acme"),
              () -> only.rest("acme"));

      for (var verb : asked) {
        assertEquals(
            "acme's template holds another edit than the one this was asked of, so nothing was"
                + " changed.",
            assertThrows(TemplateEdit.NotThatEdit.class, verb).getMessage());
      }
    }
    assertEquals(List.of(), writes(erins));
    assertThrows(NullPointerException.class, () -> edit(erins).only(null));
  }

  @Test
  void aVerbAskedOfTheEditThatIsOpenActsOnIt() throws Exception {
    var running = edited("Running");
    var stopped = edited("Stopped");
    var mark = new TemplateEdit.Editing("dana", OPENED);

    assertTrue(edit(running).only(mark).rest("acme"));
    assertTrue(edit(stopped).only(mark).resume("acme"));
    edit(stopped).only(mark).discard("acme");

    assertEquals(List.of("incus stop acme--tmpl"), writes(running));
    assertEquals(
        List.of(
            "incus start acme--tmpl",
            "incus snapshot restore acme--tmpl v1",
            "incus config set acme--tmpl user.sail.template.unproven="
                + " user.sail.template.editing.by= user.sail.template.editing.since="
                + " user.sail.template.editing.editors="),
        writes(stopped));
  }

  /**
   * A hand-over a restart runs again: the template is marked its new editor's since that time
   * already, so there is nothing to do, though it is asked of the edit as it was before.
   */
  @Test
  void aTakeOverTheBoxAlreadyDidIsDoneAndWritesNothing() throws Exception {
    var taken = edited("Running", "erin", "dana,erin");

    edit(taken).only(new TemplateEdit.Editing("dana", OPENED)).takeOver("acme", "erin", TAKEN);

    assertEquals(List.of(), writes(taken));
  }

  /**
   * A save cut between its key write and its snapshot left no mark: it is still the edit of whoever
   * saved it, and of nobody else.
   */
  @Test
  void aSaveThatWasCutIsTheEditOfWhoeverSavedIt() throws Exception {
    var cut = cutSave();

    assertEquals(
        TemplateEdit.Held.OPEN,
        edit(cut).only(new TemplateEdit.Editing("dana", OPENED)).held("acme"));
    assertEquals(
        TemplateEdit.Held.ANOTHER,
        edit(cut).only(new TemplateEdit.Editing("erin", OPENED)).held("acme"));
    assertThrows(
        TemplateEdit.NotThatEdit.class,
        () -> edit(cut).only(new TemplateEdit.Editing("erin", OPENED)).discard("acme"));
    assertEquals(List.of(), writes(cut));
  }

  /**
   * A save keeps the edit's editors until its snapshot: one cut between its key write and its
   * snapshot is still the edit of everyone who typed in it. Taken over then, its new editor joins
   * them; saved by them, the template is searched for every one's tokens, the first saver's and an
   * editor before them included.
   */
  @Test
  void aSaveCutAndThenTakenOverIsSearchedForEveryEditorSinceTheEditOpened() throws Exception {
    var cut = cutSave("finn,dana");

    edit(cut).only(new TemplateEdit.Editing("dana", OPENED)).takeOver("acme", "erin", TAKEN);
    assertEquals(
        List.of(
            "incus config set acme--tmpl user.sail.template.editing.by=erin"
                + " user.sail.template.editing.since=2026-11-17T09:15:00Z"
                + " user.sail.template.editing.editors=finn,dana,erin"),
        writes(cut));

    var takenOver =
        TemplateEditTest.incus(
            TemplateEditTest.current(
                "Stopped",
                "v2",
                ", \"user.sail.template.last\": \"v2\","
                    + " \"user.sail.template.saved.by\": \"dana\","
                    + " \"user.sail.template.saved.at\": \"2026-11-17T09:10:00Z\","
                    + " \"user.sail.template.note\": \"added jq\","
                    + " \"user.sail.template.editing.by\": \"erin\","
                    + " \"user.sail.template.editing.since\": \"2026-11-17T09:15:00Z\","
                    + " \"user.sail.template.editing.editors\": \"finn,dana,erin\""),
            TemplateEditTest.snapshots("v1"));
    var asked = new ArrayList<String>();
    edit(takenOver)
        .only(new TemplateEdit.Editing("erin", TAKEN))
        .save(
            "acme",
            "erin",
            "added rg",
            handle -> {
              asked.add(handle);
              return List.of("token-of-" + handle);
            });

    assertEquals(List.of("erin", "finn", "dana"), asked);
  }

  @Test
  void aTakeOverWhoseMarkCannotBeWrittenSaysSo() {
    var shell = edited("Stopped").onFail("incus config set acme--tmpl", "disk full");

    var failed = assertThrows(IOException.class, () -> edit(shell).takeOver("acme", "erin", TAKEN));

    assertEquals("Could not mark acme--tmpl as edited by erin: disk full", failed.getMessage());
  }

  @Test
  void aTakeOverNamesAPersonAndWhen() {
    var shell = edited("Running");

    assertEquals(
        "A template is edited by a person, and this credential names none.",
        assertThrows(IllegalArgumentException.class, () -> edit(shell).takeOver("acme", " ", TAKEN))
            .getMessage());
    assertThrows(NullPointerException.class, () -> edit(shell).takeOver("acme", "erin", null));
    assertThrows(
        IllegalArgumentException.class, () -> edit(shell).takeOver("Not A Project", "erin", TAKEN));
    assertEquals(List.of(), shell.invocations());
  }

  @Test
  void aResumeStartsAStoppedTemplateWithNobodysCredentialsAndLeavesARunningOneAlone()
      throws Exception {
    var stopped = edited("Stopped");
    var running = edited("Running");

    assertTrue(edit(stopped).resume("acme"));
    assertFalse(edit(running).resume("acme"));

    assertEquals(List.of("incus start acme--tmpl"), writes(stopped));
    assertEquals(List.of(), writes(running));
  }

  @Test
  void aRestStopsARunningTemplateItsEditStillMarkedAndLeavesAStoppedOneAlone() throws Exception {
    var running = edited("Running");
    var stopped = edited("Stopped");

    assertTrue(edit(running).rest("acme"));
    assertFalse(edit(stopped).rest("acme"));

    assertEquals(List.of("incus stop acme--tmpl"), writes(running), "nothing saved or unmarked");
    assertEquals(List.of(), writes(stopped));
  }

  @Test
  void eachIsRefusedWhileNoEditIsOpenAndChangesNothing() {
    for (var status : List.of("Running", "Stopped")) {
      var shell =
          TemplateEditTest.incus(
              TemplateEditTest.current(status, "v1", ""), TemplateEditTest.snapshots("v1"));
      var asked =
          List.<Executable>of(
              () -> edit(shell).takeOver("acme", "erin", TAKEN),
              () -> edit(shell).resume("acme"),
              () -> edit(shell).rest("acme"));

      for (var verb : asked) {
        assertEquals(NO_EDIT, assertThrows(IllegalStateException.class, verb).getMessage());
      }
      assertEquals(List.of(), writes(shell));
    }
    assertThrows(IllegalArgumentException.class, () -> edit(edited("Running")).resume("No"));
    assertThrows(IllegalArgumentException.class, () -> edit(edited("Running")).rest("No"));
  }

  /**
   * What a restart asks before it runs a cut save or discard again: an edit is open while the
   * template carries the edit mark, and while a save of it was cut between its key write and its
   * snapshot; a template whose version stands with no mark has none; and a box that has no such
   * template has it gone. Read, and nothing written.
   */
  @Test
  void aTemplateStandsToAnEditAsOpenWhileMarkedOrCutNoneOnceItsVersionStandsAndGoneWithNoInstance()
      throws Exception {
    var built =
        TemplateEditTest.incus(
            TemplateEditTest.current("Stopped", "v1", ""), TemplateEditTest.snapshots("v1"));
    var empty = TemplateEditTest.incus("[]", "[]");
    var marked = edited("Stopped");
    var cut = cutSave();

    assertEquals(TemplateEdit.Held.OPEN, edit(marked).held("acme"));
    assertEquals(
        TemplateEdit.Held.OPEN,
        edit(cut).held("acme"),
        "its keys say v2 and no snapshot of v2 was taken");
    assertEquals(TemplateEdit.Held.NONE, edit(built).held("acme"));
    assertEquals(TemplateEdit.Held.GONE, edit(empty).held("acme"));
    assertEquals(
        List.of(List.of(), List.of(), List.of(), List.of()),
        List.of(writes(marked), writes(cut), writes(built), writes(empty)));
    assertThrows(IllegalArgumentException.class, () -> edit(built).held("No"));
  }

  /** acme's template stopped, a save of dana's cut after its key write: no v2 snapshot yet. */
  private static ScriptedShellExecutor cutSave() {
    return TemplateEditTest.incus(
        TemplateEditTest.current(
            "Stopped",
            "v2",
            ", \"user.sail.template.last\": \"v2\","
                + " \"user.sail.template.saved.by\": \"dana\","
                + " \"user.sail.template.saved.at\": \"2026-11-17T09:10:00Z\","
                + " \"user.sail.template.note\": \"added jq\""),
        TemplateEditTest.snapshots("v1"));
  }

  /**
   * acme's template as dana's save left it cut between its key write and its snapshot, the edit's
   * {@code editors} kept.
   */
  private static ScriptedShellExecutor cutSave(String editors) {
    return TemplateEditTest.incus(
        TemplateEditTest.current(
            "Stopped",
            "v2",
            ", \"user.sail.template.last\": \"v2\","
                + " \"user.sail.template.saved.by\": \"dana\","
                + " \"user.sail.template.saved.at\": \"2026-11-17T09:10:00Z\","
                + " \"user.sail.template.note\": \"added jq\","
                + " \"user.sail.template.editing.editors\": \""
                + editors
                + "\""),
        TemplateEditTest.snapshots("v1"));
  }

  /** acme's template in {@code status} with dana's edit open since {@link #OPENED}. */
  private static ScriptedShellExecutor edited(String status) {
    return TemplateEditTest.incus(
        TemplateEditTest.current(status, "v1", TemplateEditTest.editingConfig("dana", OPENED, "")),
        TemplateEditTest.snapshots("v1"));
  }

  /**
   * acme's template in {@code status}, its edit marked {@code by}'s since {@link #TAKEN} and
   * listing {@code editors} as everyone who entered it.
   */
  private static ScriptedShellExecutor edited(String status, String by, String editors) {
    return TemplateEditTest.incus(
        TemplateEditTest.current(
            status,
            "v1",
            TemplateEditTest.editingConfig(
                by, TAKEN, ", \"user.sail.template.editing.editors\": \"" + editors + "\"")),
        TemplateEditTest.snapshots("v1"));
  }

  private TemplateEdit edit(ShellExec shell) {
    return new TemplateEdit(
        shell,
        shell,
        tempDir.resolve("locks"),
        tempDir.resolve("projects"),
        () -> TAKEN,
        System::nanoTime);
  }

  /** Every command that changes Incus, in order: all but its reads. */
  private static List<String> writes(ScriptedShellExecutor shell) {
    return shell.invocations().stream()
        .filter(command -> !command.startsWith("incus storage list"))
        .filter(command -> !command.startsWith("incus query"))
        .filter(command -> !command.startsWith("incus list"))
        .filter(command -> !command.startsWith("incus snapshot list"))
        .toList();
  }
}
