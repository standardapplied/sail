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
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.TemplateRecord;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;
import org.junit.jupiter.api.io.TempDir;

/**
 * This box's template verbs: a build through the one door that builds, in that door's own refusal
 * when it refuses; each verb of an edit through the engine, under the template's lock; and whether
 * something runs in the template read from Incus's running operations.
 */
class BoxTemplatesTest {

  private static final Instant OPENED = Instant.parse("2026-12-12T09:00:00Z");
  private static final Instant NOW = Instant.parse("2026-12-12T10:00:00Z");
  private static final TemplateEdit.Editing DANAS = new TemplateEdit.Editing("dana", OPENED);

  @TempDir Path dir;

  private final List<String> built = new ArrayList<>();
  private final List<String> tokensAsked = new ArrayList<>();
  private final List<String> attendanceAsked = new ArrayList<>();
  private SessionYield.Attendance attendance = SessionYield.Attendance.NONE;

  /** What asking the host who is at the template's sessions throws, while it does. */
  private IOException unread;

  /** The terminal host, which says who is at the sessions of a place as the test sets it. */
  private final SessionYield sessions =
      new SessionYield() {
        @Override
        public Hold lock(String project) {
          return NO_HOLD;
        }

        @Override
        public void end(List<String> ended, Ending ending) {}

        @Override
        public Attendance attendance(String project, String workspace) throws IOException {
          attendanceAsked.add(project + "/" + workspace);
          if (unread != null) {
            throw unread;
          }
          return attendance;
        }
      };

  private Result<TemplateResponse> building = Result.failure(ErrorCode.NOT_FOUND, "unset");

  @Test
  void aBuildGoesThroughTheDoorThatBuildsAndItsRefusalIsThrownAsItIs() {
    var box = box(edited("Running"));
    building = Result.failure(ErrorCode.CONFLICT, "acme sets no size.", Remedy.of("Set one."));

    var refused = assertThrows(ApiException.class, () -> box.build("acme"));

    building =
        Result.success(new TemplateResponse(TemplateStatuses.building("acme", "ada", 0, NOW)));
    box.build("acme");

    assertEquals(List.of("acme", "acme"), built, "one that began, or built nothing, says nothing");
    assertEquals(
        List.of(ErrorCode.CONFLICT, "acme sets no size.", Remedy.of("Set one.")),
        List.of(
            refused.failure().errorCode(),
            refused.failure().errorMessage(),
            refused.failure().remedy()));
  }

  @Test
  void aBuildThatNeverBeganIsWrittenToTheBuildsRecord() {
    box(edited("Running"))
        .neverBegan("acme", "ada", OPENED, Remedied.state("No pool.", Remedy.NONE));

    assertEquals(
        Optional.of(
            TemplateRecord.started("ada", OPENED, TemplateBuild.STEPS)
                .ended(TemplateRecord.Outcome.FAILED, NOW, "No pool.", Remedy.NONE)),
        TemplateRecord.read(TemplateRecord.fileOf(dir.resolve("projects"), "acme")));
  }

  @Test
  void anEditIsOpenedTakenOverRestedAndResumedByTheEngine() throws Exception {
    var running = edited("Running");
    var box = box(running);

    assertEquals(
        new TemplateEdit.Opened(DANAS, true),
        box.open("acme", "dana"),
        "the engine answers the edit that is open");
    box.takeOver("acme", "erin", NOW, DANAS);
    assertTrue(box.rest("acme", DANAS, false));

    assertEquals(
        List.of(
            "incus stop acme--tmpl",
            "incus config set acme--tmpl user.sail.template.editing.by=erin"
                + " user.sail.template.editing.since=2026-12-12T10:00:00Z"
                + " user.sail.template.editing.editors=dana,erin",
            "incus stop acme--tmpl"),
        writes(running));
    var stopped = edited("Stopped");
    box(stopped).resume("acme", DANAS);
    assertEquals(List.of("incus start acme--tmpl"), writes(stopped));
  }

  @Test
  void aSaveSearchesTheTemplateForItsSaversAndItsEditorsTokensAndADiscardRestoresIt()
      throws Exception {
    var saving = edited("Running");
    box(saving).save("acme", "erin", "Added jq.", DANAS);

    assertEquals(List.of("erin", "dana"), tokensAsked);
    assertTrue(
        saving.invocations().contains("incus snapshot create acme--tmpl v2"),
        String.join("\n", saving.invocations()));

    var discarding = edited("Running");
    box(discarding).discard("acme", DANAS);
    assertTrue(
        discarding.invocations().contains("incus snapshot restore acme--tmpl v1"),
        String.join("\n", discarding.invocations()));
  }

  /**
   * Every verb of an open edit is the engine's on the edit its mark names: asked of dana's edit as
   * it was at another time, a closed one's mark, each is refused and changes nothing.
   */
  @Test
  void aVerbAskedOfAnotherEditThanTheOneOpenIsRefusedAndChangesNothing() {
    var closed = new TemplateEdit.Editing("dana", OPENED.minusSeconds(60));
    var shell = edited("Running");
    var box = box(shell);
    var verbs =
        List.<Executable>of(
            () -> box.save("acme", "dana", "Added jq.", closed),
            () -> box.discard("acme", closed),
            () -> box.takeOver("acme", "erin", NOW, closed),
            () -> box.resume("acme", closed),
            () -> box.rest("acme", closed, false));

    for (var verb : verbs) {
      assertEquals(
          "acme's template holds another edit than the one this was asked of, so nothing was"
              + " changed.",
          assertThrows(TemplateEdit.NotThatEdit.class, verb).getMessage());
    }
    assertEquals(List.of(), writes(shell));
    assertEquals(List.of(), tokensAsked);
  }

  @Test
  void aTemplateStandsToAnEditAsOpenAnotherNoneOrGone() throws Exception {
    var unmarked =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus storage list --format json", TestWorkspaces.POOL)
            .onOk(
                "incus list --format json",
                TestWorkspaces.template("acme", "Stopped", null, OPENED));

    assertEquals(TemplateEdit.Held.OPEN, box(edited("Stopped")).held("acme", DANAS));
    assertEquals(
        TemplateEdit.Held.ANOTHER,
        box(edited("Stopped")).held("acme", new TemplateEdit.Editing("erin", OPENED)),
        "an edit is open, and it is not the one asked of");
    assertEquals(
        TemplateEdit.Held.NONE,
        box(unmarked).held("acme", DANAS),
        "a version stands, and nothing marks an edit");
    assertEquals(
        TemplateEdit.Held.GONE,
        box(unmarked).held("web", DANAS),
        "this box has no template of that project");
  }

  /**
   * Rule 18's measure. The scripted box runs one operation in acme's template: someone is at a
   * terminal there while the host counts a client attached, or while that operation is none of the
   * host's sessions (a shell the command line holds open); a host session nobody is attached to is
   * that one operation, and nobody.
   */
  @Test
  void someoneIsAtATerminalWhileAClientIsAttachedOrMoreRunsThereThanTheHostsSessions()
      throws Exception {
    var box = box(edited("Running"));

    assertTrue(box.attended("acme"), "one operation, no host session: the command line's shell");
    attendance = new SessionYield.Attendance(1, 0);
    assertFalse(box.attended("acme"), "the one operation is a session whose window was closed");
    attendance = new SessionYield.Attendance(1, 1);
    assertTrue(box.attended("acme"), "a client is attached to it");
    attendance = SessionYield.Attendance.NONE;
    assertFalse(box.attended("web"), "the operation names acme's template alone");
    assertEquals(List.of("acme/-tmpl", "acme/-tmpl", "acme/-tmpl", "web/-tmpl"), attendanceAsked);
  }

  /**
   * Rule 18's stop decides whether anyone is at a terminal under the template's lock, with the
   * stop: someone there keeps it running; nobody, and it stops.
   */
  @Test
  void aStopWhileAloneAsksWhoIsThereUnderTheLockAndStopsOnlyANobodysTemplate() throws Exception {
    var shell = edited("Running");
    var box = box(shell);
    attendance = new SessionYield.Attendance(1, 1);

    assertFalse(box.rest("acme", DANAS, true), "a client is attached");
    assertFalse(shell.invocations().contains("incus stop acme--tmpl"));
    unread = new IOException("the host does not answer");
    assertFalse(box.rest("acme", DANAS, true), "nobody can say who is at it");
    unread = null;
    attendance = new SessionYield.Attendance(1, 0);
    assertTrue(box.rest("acme", DANAS, true), "nobody is at it");
    assertTrue(shell.invocations().contains("incus stop acme--tmpl"));
  }

  @Test
  void whomAPersonActsAsIsReadFromTheBox() {
    var box = box(edited("Running"));

    assertEquals(Optional.of(new Actor("erin", Role.ADMIN, Actor.Lane.API)), box.acting("erin"));
    assertEquals(Optional.empty(), box.acting("ghost"));
  }

  private BoxTemplates box(ScriptedShellExecutor shell) {
    var operations =
        new TestOperations() {
          @Override
          public Result<TemplateResponse> buildTemplate(String project) {
            built.add(project);
            return building;
          }
        };
    return new BoxTemplates(
        operations,
        () ->
            new TemplateEdit(
                shell,
                shell,
                dir.resolve("locks"),
                dir.resolve("projects"),
                () -> NOW,
                System::nanoTime),
        () -> new TemplateBuild(dir.resolve("locks"), dir.resolve("projects"), () -> NOW),
        new BoxTemplates.Reads(
            handle -> {
              tokensAsked.add(handle);
              return List.of();
            },
            new BoxInstances(shell),
            sessions,
            handle ->
                Optional.of(handle)
                    .filter("erin"::equals)
                    .map(known -> new Actor(known, Role.ADMIN, Actor.Lane.API))));
  }

  /** acme's template in {@code status}, dana's edit of it open, and an exec running in it. */
  private static ScriptedShellExecutor edited(String status) {
    return new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
        .onOk("incus storage list --format json", TestWorkspaces.POOL)
        .onOk("incus list --format json", TestWorkspaces.template("acme", status, "dana", OPENED))
        .onOk(
            "incus snapshot list acme--tmpl --format json",
            "[{\"name\": \"v1\", \"created_at\": \"2026-11-12T08:00:00Z\"}]")
        .onOk(
            "incus operation list --format json",
            """
            [{"status": "Running", "resources": {"instances": ["/1.0/instances/acme--tmpl"]}},
             {"status": "Success", "resources": {"instances": ["/1.0/instances/web--tmpl"]}}]""");
  }

  /** Every command that changes Incus, in order: all but its reads. */
  private static List<String> writes(ScriptedShellExecutor shell) {
    return shell.invocations().stream()
        .filter(command -> !command.startsWith("incus storage list"))
        .filter(command -> !command.startsWith("incus query"))
        .filter(command -> !command.startsWith("incus list"))
        .filter(command -> !command.startsWith("incus snapshot list"))
        .filter(command -> !command.startsWith("incus operation list"))
        .toList();
  }
}
