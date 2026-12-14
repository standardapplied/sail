/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.access.Action;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.TestOwners;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySession;
import ai.singlr.sail.store.TemplateEdits.Ask;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * V5 rule 27 at the terminal host's doors: a project's template, its place {@code -tmpl}, admits
 * the editor of its open edit alone, for a terminal; no other admin, no one after they left the
 * channel or while the box runs a verb on the edit, and no files and no agent for anyone.
 */
class TemplateDoorsTest {

  private static final String TEMPLATE = PtyMessage.TEMPLATE_PLACE;
  private static final String NOT_THE_EDITOR =
      "Only the person editing app's template opens its terminal.";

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
  void theTemplatesPlaceIsItsProjectsTemplateInstance() {
    var origin =
        new PtySession.Origin("app-1", "i-1", "ada", "app", null, List.of("bash"), TEMPLATE);

    assertEquals(WorkspaceTemplate.nameOf("app"), origin.instance());
  }

  @Test
  void theEditorOfTheOpenEditIsAdmittedForATerminalAndNoOtherAdmin() throws Exception {
    bench.opened("ada");
    var lane = lane(incus("Running"));

    lane.admitProject("app", TEMPLATE, admin("ada"));
    lane.admitWorkspace("app", TEMPLATE, Action.USE_WORKSPACE, admin("ada"));
    lane.admitWorkspace("app", TEMPLATE, Action.ENTER_WORKSPACE, admin("ada"));

    var refused =
        assertThrows(
            Remedied.Io.class,
            () -> lane.admitWorkspace("app", TEMPLATE, Action.USE_WORKSPACE, admin("erin")));
    assertEquals(NOT_THE_EDITOR, refused.reason());
    assertEquals(
        Remedy.of("Take the edit over in the channel's Environment, or ask its editor."),
        refused.remedy());
  }

  @Test
  void aTakeOverMovesTheDoorToItsNewEditor() throws Exception {
    bench.opened("ada");
    bench.edit("erin", new Ask.TakeOver(bench.ada));
    bench.executor.quiesce();
    var lane = lane(incus("Stopped"));

    lane.admitWorkspace("app", TEMPLATE, Action.USE_WORKSPACE, admin("erin"));
    assertEquals(NOT_THE_EDITOR, refused(lane, admin("ada")));
  }

  @Test
  void noOneIsAdmittedWhileNoEditIsOpenOrTheBoxRunsAVerbOnIt() {
    var lane = lane(incus("Running"));
    assertEquals(NOT_THE_EDITOR, refused(lane, admin("ada")), "no edit is open");

    bench.cut(() -> bench.edit("ada", new Ask.Open()));
    assertEquals(NOT_THE_EDITOR, refused(lane, admin("ada")), "it is being opened");
  }

  @Test
  void theEditorWhoLeftTheChannelOrIsNoAdminNowIsRefused() {
    bench.opened("ada");
    var lane = lane(incus("Running"));

    assertEquals(
        NOT_THE_EDITOR,
        refused(lane, new PtyIdentity.Person(new Actor("ada", Role.MEMBER, Actor.Lane.API))),
        "the server's record alone does not admit one who may no longer build and edit");
    assertEquals(
        NOT_THE_EDITOR,
        refused(
            lane,
            new PtyIdentity.Person(
                new Actor("ada", Role.MEMBER, Actor.Lane.API)
                    .withScope(ProjectScope.of(List.of("elsewhere"))))),
        "nor one whose scope no longer holds the project");
    bench.stores.channels().removeMember(bench.ada, bench.channel, bench.ada);
    assertEquals(NOT_THE_EDITOR, refused(lane, admin("ada")), "she left the channel");
  }

  @Test
  void aTemplateOpensNoFilesAndStartsNoAgentForItsEditorEither() {
    bench.opened("ada");
    var lane = lane(incus("Running"));

    assertEquals(
        "A template's files are not opened here: its editor changes it in its terminal.",
        assertThrows(Remedied.Io.class, () -> lane.admitFiles("app", TEMPLATE, admin("ada")))
            .reason());
    assertEquals(
        "No agent starts in a template: it holds nobody's sign-in.",
        assertThrows(
                Remedied.Io.class,
                () ->
                    lane.admitAgent(
                        "app",
                        TEMPLATE,
                        new PtyMessage.Agent("claude-code", "", true, false),
                        admin("ada")))
            .reason());
  }

  @Test
  void enteringTheTemplateStartsItWhenItStoppedWithNobodysCredentials() throws Exception {
    bench.opened("ada");
    var stopped = incus("Stopped");
    var running = incus("Running");

    lane(stopped).enterWorkspace("app", TEMPLATE, admin("ada"), WorkspaceDoors.TERMINAL);
    lane(running).enterWorkspace("app", TEMPLATE, admin("ada"), WorkspaceDoors.TERMINAL);

    assertEquals(List.of("incus start app--tmpl"), writes(stopped));
    assertEquals(List.of(), writes(running));
    assertEquals(
        NOT_THE_EDITOR,
        assertThrows(
                Remedied.Io.class,
                () ->
                    lane(stopped)
                        .enterWorkspace("app", TEMPLATE, admin("erin"), WorkspaceDoors.TERMINAL))
            .reason());
    assertEquals(List.of("incus start app--tmpl"), writes(stopped), "refused before Incus");
  }

  /**
   * The race of a session's start and a take-over. Ada passed the door a moment ago, on the
   * server's record as it was then; erin's take-over has since stopped the template and marked it
   * hers. Ada's enter compares the mark she was admitted to under the template's lock, finds
   * another, and starts nothing for her.
   */
  @Test
  void enteringATemplateTakenOverSinceTheDoorAdmittedItsEditorStartsNothing() {
    bench.opened("ada");
    var taken =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus storage list --format json", TestWorkspaces.POOL)
            .onOk(
                "incus list --format json",
                TestWorkspaces.template(
                    "app", "Stopped", "erin", TemplateBench.AT.plusSeconds(60)));

    var refused =
        assertThrows(
            Remedied.Io.class,
            () ->
                lane(taken).enterWorkspace("app", TEMPLATE, admin("ada"), WorkspaceDoors.TERMINAL));

    assertEquals(NOT_THE_EDITOR, refused.reason());
    assertEquals(List.of(), writes(taken), "erin's template is not started for ada");
  }

  /**
   * A session is created after its enter returned, so the door is asked once more when it runs: a
   * take-over asked in between is in the server's record by then, and whoever lost the edit is
   * refused, for the host to end the session. A workspace is asked nothing again.
   */
  @Test
  void aSessionThatRunsInATemplateIsItsEditorsStillOrItIsRefused() throws Exception {
    bench.opened("ada");
    var lane = lane(incus("Running"));

    lane.enteredWorkspace("app", TEMPLATE, admin("ada"));
    lane.enteredWorkspace("app", "fix-login", admin("erin"));
    bench.cut(() -> bench.edit("erin", new Ask.TakeOver(bench.ada)));

    assertEquals(
        NOT_THE_EDITOR,
        assertThrows(Remedied.Io.class, () -> lane.enteredWorkspace("app", TEMPLATE, admin("ada")))
            .reason(),
        "a take-over was asked since: it is no longer hers");
    assertEquals(
        NOT_THE_EDITOR,
        assertThrows(Remedied.Io.class, () -> lane.enteredWorkspace("app", TEMPLATE, admin("erin")))
            .reason(),
        "nor erin's until the box handed it over");
  }

  /**
   * The sweep's question of a session that runs: its editor keeps it while the box saves their edit
   * (a save that fails leaves the edit, and its terminal, as they were), and loses it to a
   * take-over. A workspace is asked nothing.
   */
  @Test
  void aRunningSessionIsItsEditorsThroughTheirSaveAndNotAfterATakeOver() throws Exception {
    bench.opened("ada");
    var lane = lane(incus("Running"));
    bench.cut(() -> bench.edit("ada", new Ask.Save("Added jq.")));

    lane.typingWorkspace("app", TEMPLATE, admin("ada"));
    lane.typingWorkspace("app", "fix-login", admin("erin"));
    assertEquals(
        NOT_THE_EDITOR,
        assertThrows(Remedied.Io.class, () -> lane.typingWorkspace("app", TEMPLATE, admin("erin")))
            .reason());

    bench.db.execute("UPDATE template_edits SET phase = 'open'");
    bench.cut(() -> bench.edit("erin", new Ask.TakeOver(bench.ada)));
    assertEquals(
        NOT_THE_EDITOR,
        assertThrows(Remedied.Io.class, () -> lane.typingWorkspace("app", TEMPLATE, admin("ada")))
            .reason(),
        "taken over: no longer hers");
  }

  @Test
  void enteringATemplateTheBoxHoldsNoEditOfOrCannotStartIsRefusedInWords() {
    bench.opened("ada");
    var unmarked =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus storage list --format json", TestWorkspaces.POOL)
            .onOk(
                "incus list --format json",
                TestWorkspaces.template("app", "Stopped", null, TemplateBench.AT));
    var failing = incus("Stopped").onFail("incus start app--tmpl", "no space left");

    assertEquals(
        "app's template has no edit open.",
        assertThrows(
                Remedied.Io.class,
                () ->
                    lane(unmarked)
                        .enterWorkspace("app", TEMPLATE, admin("ada"), WorkspaceDoors.TERMINAL))
            .reason());
    var unfinished =
        assertThrows(
            PtyAdmission.Unavailable.class,
            () ->
                lane(failing)
                    .enterWorkspace("app", TEMPLATE, admin("ada"), WorkspaceDoors.TERMINAL));
    assertEquals("The runner could not finish that.", unfinished.reason());
    assertInstanceOf(Exception.class, unfinished.getCause());
    assertTrue(writes(unmarked).isEmpty());
  }

  @Test
  void enteringATemplateInterruptedKeepsTheInterruptAndIsTheRunnersOutage() {
    bench.opened("ada");
    var incus = incus("Stopped");
    var interrupted =
        new ShellExec() {
          @Override
          public Result exec(List<String> command)
              throws IOException, InterruptedException, TimeoutException {
            return exec(command, null, Duration.ZERO);
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout)
              throws IOException, InterruptedException, TimeoutException {
            if (command.contains("start")) {
              throw new InterruptedException();
            }
            return incus.exec(command, workDir, timeout);
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    var lane =
        new HostLanes.Pty(
            bench.db,
            TestAuth.roles(bench.db, new SyncConfig("main", null, "root", "box")),
            null,
            new BoxInstances(incus),
            TestWorkspaces.over(incus),
            project -> Optional.of(TestDefinitions.named(project)),
            TestOwners::of,
            interrupted);

    assertThrows(
        PtyAdmission.Unavailable.class,
        () -> lane.enterWorkspace("app", TEMPLATE, admin("ada"), WorkspaceDoors.TERMINAL));

    assertTrue(Thread.interrupted(), "the interrupt is kept for the host's thread");
  }

  /**
   * V5 rule 5 beside rule 2: an admin scoped to another project who is a member of the channel
   * reads its Environment by membership, and neither builds nor edits its template. The store
   * decides it so ({@code may.template} false, every verb refused) and so does the terminal host,
   * at the project's door and at the template's: the two never disagree about whom the template's
   * terminal is for.
   */
  @Test
  void anAdminScopedElsewhereWhoIsAMemberIsRefusedTheTemplateByTheStoreAndTheHostAlike() {
    bench.opened("ada");
    var scoped =
        new PtyIdentity.Person(
            TemplateBench.admin("ada").withScope(ProjectScope.of(List.of("elsewhere"))));
    var lane = lane(incus("Running"));

    assertEquals(Boolean.FALSE, bench.may("ada", scoped.actor()).get("template"));
    assertThrows(Remedied.Io.class, () -> lane.admitProject("app", TEMPLATE, scoped));
    assertEquals(NOT_THE_EDITOR, refused(lane, scoped));
    assertEquals(Boolean.TRUE, bench.may("ada", admin("ada").actor()).get("template"));
  }

  private static String refused(HostLanes.Pty lane, PtyIdentity.Person who) {
    return assertThrows(
            Remedied.Io.class,
            () -> lane.admitWorkspace("app", TEMPLATE, Action.USE_WORKSPACE, who))
        .reason();
  }

  private static PtyIdentity.Person admin(String handle) {
    return new PtyIdentity.Person(TemplateBench.admin(handle));
  }

  /** The box's Incus holding app's template in {@code status}, ada's edit of it marked. */
  private static ScriptedShellExecutor incus(String status) {
    return new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
        .onOk("incus storage list --format json", TestWorkspaces.POOL)
        .onOk(
            "incus list --format json",
            TestWorkspaces.template("app", status, "ada", TemplateBench.AT));
  }

  private HostLanes.Pty lane(ScriptedShellExecutor incus) {
    return new HostLanes.Pty(
        bench.db,
        TestAuth.roles(bench.db, new SyncConfig("main", null, "root", "box")),
        null,
        new BoxInstances(incus),
        TestWorkspaces.over(incus),
        project -> Optional.of(TestDefinitions.named(project)),
        TestOwners::of,
        incus);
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
