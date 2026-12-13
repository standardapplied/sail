/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.config.ProjectDefinition;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.LongSupplier;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.NullSource;
import org.junit.jupiter.params.provider.ValueSource;

/**
 * Hand-editing a project's template: opening, saving with clean and rollback, discarding, note
 * validation, interaction with builds and cut-short cleanup, and reading status.
 */
class TemplateEditTest {

  private static final Instant AT = Instant.parse("2026-11-17T09:00:00Z");
  private static final Instant SAVED_AT = Instant.parse("2026-11-17T09:15:00Z");
  private static final String ZFS =
      "[{\"name\": \"tank\", \"driver\": \"zfs\", \"config\": {\"zfs.pool_name\": \"tank\"}}]";

  @TempDir Path tempDir;

  private static ProjectDefinition acme() {
    return new ProjectDefinition(
        "acme",
        "Acme",
        new ProjectDefinition.Resources(2, "4GB", "50GB"),
        "ubuntu/24.04",
        null,
        null,
        List.of(new ProjectDefinition.Repo("https://github.com/acme/app.git", "app", null)),
        null,
        null,
        null,
        null);
  }

  private static String inputs() {
    return ProjectProvisioner.inputs(acme(), Optional.empty());
  }

  private static String template(String status, String extraConfig) {
    return """
        [{"name": "acme--tmpl", "status": "%s", "type": "container",
          "created_at": "2026-11-12T09:00:00Z",
          "config": {"user.sail.template.of": "acme"%s},
          "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}]"""
        .formatted(status, extraConfig);
  }

  static String current(String status, String version, String extra) {
    return template(
        status,
        ", \"user.sail.template.current\": \"%s\", \"user.sail.template.inputs\": \"%s\"%s"
            .formatted(version, inputs(), extra));
  }

  static String editingConfig(String by, Instant since, String extra) {
    return ", \"user.sail.template.editing.by\": \"%s\", \"user.sail.template.editing.since\": \"%s\"%s"
        .formatted(by, since, extra);
  }

  static String snapshots(String... names) {
    return "["
        + String.join(
            ",",
            List.of(names).stream()
                .map(n -> "{\"name\": \"" + n + "\", \"created_at\": \"2026-11-12T08:00:00Z\"}")
                .toList())
        + "]";
  }

  static ScriptedShellExecutor incus(String instances, String snaps) {
    return new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
        .onOk("incus storage list --format json", ZFS)
        .onOk("incus list --format json", instances)
        .onOk("incus snapshot list acme--tmpl --format json", snaps);
  }

  private Path locks() {
    return tempDir.resolve("locks");
  }

  private Path projects() {
    return tempDir.resolve("projects");
  }

  private TemplateEdit edit(ShellExec shell, Instant now) {
    return edit(shell, shell, now, System::nanoTime);
  }

  private TemplateEdit edit(ShellExec observer, ShellExec shell, Instant now, LongSupplier nanos) {
    return new TemplateEdit(observer, shell, locks(), projects(), () -> now, nanos);
  }

  @Test
  void openIsRefusedWhenTemplateIsMissingOrHasNoCurrentVersion() {
    var missing = incus("[]", "[]");
    var noVersion = incus(template("Stopped", ""), "[]");
    var noSnapshot = incus(current("Stopped", "v1", ""), "[]");
    var noRecord = incus(template("Stopped", ""), snapshots("v1"));

    for (var shell : List.of(missing, noVersion, noSnapshot, noRecord)) {
      var refused =
          assertThrows(IllegalStateException.class, () -> edit(shell, AT).open("acme", "dana"));
      assertEquals(
          "acme's template has no current version to edit. Build it first: sail project template"
              + " build acme.",
          refused.getMessage());
      assertFalse(shell.invocations().stream().anyMatch(c -> c.startsWith("incus start")));
      assertFalse(shell.invocations().stream().anyMatch(c -> c.startsWith("incus config set")));
    }
  }

  @Test
  void openIsRefusedWhenABuildRecordHasNoOutcome() {
    var shell = incus(current("Stopped", "v1", ""), snapshots("v1"));
    TemplateRecord.started("uday", AT, TemplateBuild.STEPS)
        .at(9, AT)
        .write(TemplateRecord.fileOf(projects(), "acme"));

    var refused =
        assertThrows(IllegalStateException.class, () -> edit(shell, AT).open("acme", "dana"));

    assertEquals(
        "acme's template has a build that did not finish (started by uday at 2026-11-17T09:00:00Z),"
            + " so no edit can open yet. Wait for it to finish or be cleaned, or build it again:"
            + " sail project template build acme.",
        refused.getMessage());
    assertEquals(List.of(), shell.invocations());
  }

  @Test
  void openIsRefusedWhenTemplateIsMarkedUnproven() {
    var shell =
        incus(
            current("Stopped", "v1", ", \"user.sail.template.unproven\": \"1\""), snapshots("v1"));

    var refused =
        assertThrows(IllegalStateException.class, () -> edit(shell, AT).open("acme", "dana"));

    assertEquals(
        "acme's template may hold credentials from a build that did not finish, so it cannot be"
            + " edited. Build it again first: sail project template build acme.",
        refused.getMessage());
    assertFalse(shell.invocations().stream().anyMatch(c -> c.startsWith("incus start")));
    assertFalse(shell.invocations().stream().anyMatch(c -> c.startsWith("incus config set")));
  }

  @ParameterizedTest
  @ValueSource(strings = {"uday", "dana"})
  void openOnAnEditAlreadyOpenAnswersThatEditForItsOpenerOrAnotherAndLeavesItsMarkAlone(
      String caller) throws Exception {
    var shell = incus(current("Running", "v1", editingConfig("uday", AT, "")), snapshots("v1"));

    var entered = edit(shell, SAVED_AT).open("acme", caller);

    assertEquals(new TemplateEdit.Opened(new TemplateEdit.Editing("uday", AT), true), entered);
    assertEquals(
        caller.equals("uday")
            ? List.of()
            : List.of(
                List.of(
                    "incus",
                    "config",
                    "set",
                    "acme--tmpl",
                    "user.sail.template.editing.editors=uday,dana")),
        shell.arguments().stream()
            .filter(a -> a.getFirst().equals("incus"))
            .filter(a -> List.of("start", "stop", "exec", "config").contains(a.get(1)))
            .toList(),
        "a running template is entered as it is, its mark unwritten and nothing run in it:"
            + " another who enters it is listed among its editors, and that is all");
  }

  @Test
  void openOnAnEditAlreadyOpenStartsATemplateThatStoppedWithNoCredentialsAndNoNewMark()
      throws Exception {
    var shell = incus(current("Stopped", "v1", editingConfig("uday", AT, "")), snapshots("v1"));

    var entered = edit(shell, SAVED_AT).open("acme", "dana");

    assertEquals(new TemplateEdit.Opened(new TemplateEdit.Editing("uday", AT), true), entered);
    assertEquals(
        List.of(
            List.of(
                "incus",
                "config",
                "set",
                "acme--tmpl",
                "user.sail.template.editing.editors=uday,dana"),
            List.of("incus", "start", "acme--tmpl")),
        shell.arguments().stream()
            .filter(a -> a.getFirst().equals("incus"))
            .filter(a -> List.of("start", "stop", "exec", "config").contains(a.get(1)))
            .toList());
  }

  @Test
  void openStartsAStoppedTemplateAndWritesBothEditKeysInOneCallWithNoCredentials()
      throws Exception {
    var shell = incus(current("Stopped", "v1", ""), snapshots("v1"));

    var opened = edit(shell, AT).open("acme", "dana");

    assertEquals(new TemplateEdit.Opened(new TemplateEdit.Editing("dana", AT), false), opened);
    var calls = shell.invocations();
    var start = calls.indexOf("incus start acme--tmpl");
    var mark =
        calls.indexOf(
            "incus config set acme--tmpl user.sail.template.editing.by=dana"
                + " user.sail.template.editing.since=2026-11-17T09:00:00Z"
                + " user.sail.template.editing.editors=dana");
    assertTrue(start >= 0 && start < mark, String.valueOf(calls));
    assertFalse(calls.stream().anyMatch(c -> c.contains("git-credentials")));
    assertFalse(calls.stream().anyMatch(c -> c.contains("authorized_keys")));
    assertFalse(calls.stream().anyMatch(c -> c.contains("sail-strip")));
  }

  @Test
  void openDoesNotStartAnAlreadyRunningTemplate() throws Exception {
    var shell = incus(current("Running", "v1", ""), snapshots("v1"));

    var opened = edit(shell, AT).open("acme", "dana");

    assertEquals(new TemplateEdit.Opened(new TemplateEdit.Editing("dana", AT), false), opened);
    assertFalse(shell.invocations().contains("incus start acme--tmpl"));
    assertTrue(
        shell
            .invocations()
            .contains(
                "incus config set acme--tmpl user.sail.template.editing.by=dana"
                    + " user.sail.template.editing.since=2026-11-17T09:00:00Z"
                    + " user.sail.template.editing.editors=dana"));
  }

  @Test
  void openStopsATemplateItStartedWhenWritingTheEditMarkFails() {
    var shell =
        incus(current("Stopped", "v1", ""), snapshots("v1"))
            .onFail("incus config set acme--tmpl", "disk full");

    assertThrows(IOException.class, () -> edit(shell, AT).open("acme", "dana"));

    assertTrue(shell.invocations().contains("incus start acme--tmpl"));
    assertTrue(shell.invocations().contains("incus stop acme--tmpl"));
  }

  @ParameterizedTest
  @ValueSource(booleans = {false, true})
  void openRefusesBusyWhenTheTemplateLockIsHeldPastCreateWaitWhetherOrNotAnEditIsOpen(
      boolean editing) throws Exception {
    var shell =
        incus(
            current("Stopped", "v1", editing ? editingConfig("uday", AT, "") : ""),
            snapshots("v1"));
    var step = new AtomicInteger();
    long[] clock = {0L, Workspaces.CREATE_WAIT.toNanos()};
    LongSupplier ticks = () -> clock[Math.min(step.getAndIncrement(), clock.length - 1)];
    var refused = new AtomicReference<Exception>();

    try (var held = ContainerConfig.hold(locks(), "acme--tmpl")) {
      var opener =
          Thread.ofPlatform()
              .start(
                  () -> {
                    try {
                      edit(shell, shell, AT, ticks).open("acme", "dana");
                    } catch (Exception e) {
                      refused.set(e);
                    }
                  });
      opener.join(TimeUnit.SECONDS.toMillis(30));
      assertEquals(Thread.State.TERMINATED, opener.getState());
    }

    assertInstanceOf(Workspaces.Busy.class, refused.get());
    assertEquals(List.of(), shell.invocations());
  }

  @Test
  void saveRunsCleanBeforeStopBeforeOneKeyWriteBeforeSnapshotAndLeavesInputsUntouched()
      throws Exception {
    var shell =
        incus(
            current(
                "Running",
                "v1",
                editingConfig("uday", AT, ", \"user.sail.template.last\": \"v3\"")),
            snapshots("v1"));

    var saved =
        edit(shell, SAVED_AT)
            .save(
                "acme",
                "dana",
                "  installed jq and ripgrep  ",
                who ->
                    "dana".equals(who)
                        ? List.of("ghp_dana")
                        : "uday".equals(who) ? List.of("ghp_uday") : List.of());

    assertEquals(
        new TemplateEdit.SavedVersion(
            "acme",
            "acme--tmpl",
            "v4",
            new TemplateEdit.Saved("dana", SAVED_AT, "installed jq and ripgrep")),
        saved);
    var calls = shell.invocations();
    assertFalse(calls.contains("incus start acme--tmpl"), "already running");
    var settled = indexOf(calls, "sail-settled");
    var strip = indexOf(calls, "sail-strip");
    var held = indexOf(calls, "sail-held");
    var stop = calls.indexOf("incus stop acme--tmpl");
    var keyWrite =
        shell
            .arguments()
            .indexOf(
                List.of(
                    "incus",
                    "config",
                    "set",
                    "acme--tmpl",
                    "user.sail.template.current=v4",
                    "user.sail.template.last=v4",
                    "user.sail.template.saved.by=dana",
                    "user.sail.template.saved.at=2026-11-17T09:15:00Z",
                    "user.sail.template.note=installed jq and ripgrep",
                    "user.sail.template.editing.by=",
                    "user.sail.template.editing.since="));
    var snapshot = calls.indexOf("incus snapshot create acme--tmpl v4");
    var forgotten =
        calls.indexOf("incus config set acme--tmpl user.sail.template.editing.editors=");
    assertTrue(
        0 <= settled
            && settled < strip
            && strip < held
            && held < stop
            && stop < keyWrite
            && keyWrite < snapshot
            && snapshot < forgotten,
        String.join("\n", calls));
    assertEquals(
        2L,
        calls.stream().filter(c -> c.startsWith("incus config set")).count(),
        "one key write before the snapshot, which so carries no edit mark, and the editors"
            + " forgotten after it, so a save cut between the two is still every editor's");
    assertTrue(
        shell.inputs().contains("ghp_dana\nghp_uday\n"),
        "searched for both saver and opener tokens: " + shell.inputs());
    assertFalse(
        calls.get(keyWrite).contains(WorkspaceTemplate.INPUTS_KEY),
        "inputs key must stay untouched: " + calls.get(keyWrite));
  }

  @Test
  void saveStartsAStoppedTemplateFirst() throws Exception {
    var shell = incus(current("Stopped", "v1", editingConfig("dana", AT, "")), snapshots("v1"));

    var saved = edit(shell, SAVED_AT).save("acme", "dana", "added tool", who -> List.of());

    assertEquals("v2", saved.version());
    var calls = shell.invocations();
    var start = calls.indexOf("incus start acme--tmpl");
    var settled = indexOf(calls, "sail-settled");
    assertTrue(start >= 0 && start < settled, String.join("\n", calls));
  }

  @Test
  void saveRefusesWhenATokenIsFoundNamingTheFileLeavingEditOpenAndRunningTemplateRunning() {
    var shell =
        incus(current("Running", "v1", editingConfig("dana", AT, "")), snapshots("v1"))
            .on(
                "sail-held",
                new ShellExec.Result(1, "a token this build was given in /home/dev/leak", ""));

    var refused =
        assertThrows(
            IllegalStateException.class,
            () ->
                edit(shell, SAVED_AT)
                    .save("acme", "dana", "added tool", who -> List.of("ghp_dana")));

    assertInstanceOf(Remedied.class, refused);
    assertEquals(
        "acme--tmpl was not snapshotted: it still holds a token this build was given in"
            + " /home/dev/leak. Remove it in acme--tmpl, then save again (sail project template"
            + " save acme --note \"<what changed>\") or discard (sail project template discard"
            + " acme).",
        refused.getMessage());
    var calls = shell.invocations();
    assertFalse(calls.stream().anyMatch(c -> c.startsWith("incus snapshot create")));
    assertFalse(calls.stream().anyMatch(c -> c.startsWith("incus config set")));
    assertFalse(calls.stream().anyMatch(c -> c.contains("unproven")));
    assertFalse(calls.contains("incus stop acme--tmpl"), "found running, left running");
  }

  @Test
  void saveStopsAStoppedTemplateItStartedWhenCleanFailsAndNeverMarksUnproven() {
    var shell =
        incus(current("Stopped", "v1", editingConfig("dana", AT, "")), snapshots("v1"))
            .on("sail-settled", new ShellExec.Result(1, "systemd says it is maintenance", ""));

    assertThrows(
        WorkspaceCredentials.Unsettled.class,
        () -> edit(shell, SAVED_AT).save("acme", "dana", "added tool", who -> List.of()));

    var calls = shell.invocations();
    assertTrue(calls.contains("incus start acme--tmpl"));
    assertTrue(calls.contains("incus stop acme--tmpl"), "started here, stopped again on failure");
    assertFalse(calls.stream().anyMatch(c -> c.contains("unproven")));
    assertFalse(calls.stream().anyMatch(c -> c.startsWith("incus config set")));
    assertFalse(calls.stream().anyMatch(c -> c.startsWith("incus snapshot create")));
  }

  @Test
  void saveRestoresEveryChangedKeyExceptLastWhenSnapshotFails() {
    var earlierSaved =
        ", \"user.sail.template.saved.by\": \"uday\","
            + " \"user.sail.template.saved.at\": \"2026-11-16T10:00:00Z\","
            + " \"user.sail.template.note\": \"earlier change\"";
    var shell =
        incus(
                current("Running", "v2", editingConfig("dana", AT, earlierSaved)),
                snapshots("v1", "v2"))
            .onFail("incus snapshot create acme--tmpl v3", "pool full");

    assertThrows(
        IOException.class,
        () -> edit(shell, SAVED_AT).save("acme", "dana", "new change", who -> List.of()));

    assertTrue(
        shell
            .arguments()
            .contains(
                List.of(
                    "incus",
                    "config",
                    "set",
                    "acme--tmpl",
                    "user.sail.template.current=v2",
                    "user.sail.template.saved.by=uday",
                    "user.sail.template.saved.at=2026-11-16T10:00:00Z",
                    "user.sail.template.note=earlier change",
                    "user.sail.template.editing.by=dana",
                    "user.sail.template.editing.since=2026-11-17T09:00:00Z",
                    "user.sail.template.editing.editors=")),
        String.join("\n", shell.invocations()));
    assertFalse(
        shell.arguments().getLast().stream()
            .anyMatch(a -> a.startsWith("user.sail.template.last=")),
        "last stays bumped so v3 is never given twice");
  }

  @Test
  void saveIsRefusedWhenNoEditIsOpen() {
    var shell = incus(current("Stopped", "v1", ""), snapshots("v1"));

    var refused =
        assertThrows(
            IllegalStateException.class,
            () -> edit(shell, SAVED_AT).save("acme", "dana", "added tool", who -> List.of()));

    assertEquals(
        "acme's template has no edit open. Open one first: sail project template edit acme.",
        refused.getMessage());
    assertFalse(shell.invocations().stream().anyMatch(c -> c.startsWith("incus start")));
  }

  @ParameterizedTest
  @ValueSource(strings = {"", "   ", "line1\nline2", "hello\n", "a\tb", "\ta", "---!!!...", "!!!"})
  void noteValidationRejectsBadNotesBeforeReadingIncus(String badNote) {
    var shell = incus(current("Running", "v1", editingConfig("dana", AT, "")), snapshots("v1"));

    assertThrows(
        IllegalArgumentException.class,
        () -> edit(shell, SAVED_AT).save("acme", "dana", badNote, who -> List.of()));

    assertEquals(List.of(), shell.invocations());
  }

  @Test
  void noteValidationRejectsNullAnd201CharsAndAcceptsExactly200() {
    assertEquals(
        "A note describing what changed is required.",
        assertThrows(IllegalArgumentException.class, () -> TemplateEdit.validateNote(null))
            .getMessage());
    assertEquals(
        "The note is 201 characters, and must be at most 200.",
        assertThrows(
                IllegalArgumentException.class, () -> TemplateEdit.validateNote("a".repeat(201)))
            .getMessage());
    assertEquals(
        "The note cannot contain control characters such as newlines or tabs.",
        assertThrows(IllegalArgumentException.class, () -> TemplateEdit.validateNote("ok\nmore"))
            .getMessage());
    assertEquals(
        "The note cannot contain control characters such as newlines or tabs.",
        assertThrows(IllegalArgumentException.class, () -> TemplateEdit.validateNote("ok\tmore"))
            .getMessage());
    assertEquals(
        "The note must include at least one letter or digit.",
        assertThrows(IllegalArgumentException.class, () -> TemplateEdit.validateNote("---!!!"))
            .getMessage());
    var exact200 = "a".repeat(200);
    assertEquals(exact200, TemplateEdit.validateNote("  " + exact200 + "  "));
  }

  @Test
  void discardStopsRestoresNewestSnapshotAndClearsEditKeys() throws Exception {
    var shell =
        incus(current("Running", "v2", editingConfig("dana", AT, "")), snapshots("v1", "v2"));

    var restored = edit(shell, SAVED_AT).discard("acme");

    assertEquals("v2", restored);
    var calls = shell.invocations();
    var stop = calls.indexOf("incus stop acme--tmpl");
    var restore = calls.indexOf("incus snapshot restore acme--tmpl v2");
    var clear =
        calls.indexOf(
            "incus config set acme--tmpl user.sail.template.unproven="
                + " user.sail.template.editing.by= user.sail.template.editing.since="
                + " user.sail.template.editing.editors=");
    assertTrue(0 <= stop && stop < restore && restore < clear, String.join("\n", calls));
  }

  @Test
  void discardWorksWhenTemplateWasStoppedMeanwhile() throws Exception {
    var shell = incus(current("Stopped", "v2", editingConfig("dana", AT, "")), snapshots("v2"));

    assertEquals("v2", edit(shell, SAVED_AT).discard("acme"));
    assertFalse(shell.invocations().contains("incus stop acme--tmpl"));
    assertTrue(shell.invocations().contains("incus snapshot restore acme--tmpl v2"));
  }

  @Test
  void discardIsRefusedWhenNoEditIsOpen() {
    var shell = incus(current("Stopped", "v1", ""), snapshots("v1"));

    var refused =
        assertThrows(IllegalStateException.class, () -> edit(shell, SAVED_AT).discard("acme"));

    assertEquals(
        "acme's template has no edit open. Open one first: sail project template edit acme.",
        refused.getMessage());
    assertFalse(shell.invocations().stream().anyMatch(c -> c.startsWith("incus snapshot restore")));
  }

  @Test
  void buildIsRefusedWhileEditingWhenDefinitionChangedAndCurrentStillAnswersWhenUnchanged()
      throws Exception {
    var shell = incus(current("Running", "v1", editingConfig("dana", AT, "")), snapshots("v1"));
    var lane = new WorkspaceTemplate(shell, shell, locks());
    var built = new AtomicInteger();

    var same =
        lane.ensure(
            acme(),
            new WorkspaceTemplate.Source(
                "tank",
                inputs(),
                Set.of("acme")::contains,
                (t, f) -> built.incrementAndGet(),
                List.of()));
    assertFalse(same.built());
    assertEquals("v1", same.version());
    assertEquals(0, built.get());

    var refused =
        assertThrows(
            IllegalStateException.class,
            () ->
                lane.ensure(
                    acme(),
                    new WorkspaceTemplate.Source(
                        "tank",
                        "changed-inputs",
                        Set.of("acme")::contains,
                        (t, f) -> built.incrementAndGet(),
                        List.of(),
                        new WorkspaceTemplate.Recorder() {
                          @Override
                          public void started() {
                            built.incrementAndGet();
                          }
                        })));
    assertEquals(
        "acme's template is being edited by dana since 2026-11-17T09:00:00Z, so it is not"
            + " built. Save it (sail project template save acme --note \"<what changed>\") or"
            + " discard it (sail project template discard acme).",
        refused.getMessage());
    assertEquals(0, built.get());
  }

  @Test
  void afterASaveEnsureWithUnchangedDefinitionBuildsNothing() throws Exception {
    var savedJson =
        current(
            "Stopped",
            "v2",
            ", \"user.sail.template.last\": \"v2\", \"user.sail.template.saved.by\": \"dana\","
                + " \"user.sail.template.saved.at\": \"2026-11-17T09:15:00Z\","
                + " \"user.sail.template.note\": \"added jq\"");
    var shell = incus(savedJson, snapshots("v1", "v2"));
    var built = new AtomicInteger();

    var result =
        new WorkspaceTemplate(shell, shell, locks())
            .ensure(
                acme(),
                new WorkspaceTemplate.Source(
                    "tank",
                    inputs(),
                    Set.of("acme")::contains,
                    (t, f) -> built.incrementAndGet(),
                    List.of()));

    assertFalse(result.built());
    assertEquals("v2", result.version());
    assertEquals(0, built.get());
  }

  @Test
  void endCutShortLeavesAnOpenEditAloneWithNothingRunAgainstTheTemplate() throws Exception {
    var shell = incus(current("Running", "v1", editingConfig("dana", AT, "")), snapshots("v1"));
    var records = new TemplateBuild(locks(), projects(), () -> AT);
    var service =
        new TemplateBuildService(
            records,
            new WorkspaceTemplate(shell, shell, locks()),
            shell,
            who -> List.of(),
            e -> {},
            project -> {});

    service.endCutShort(List.of("acme"));

    assertEquals(List.of(), shell.invocations());
    var status = service.status(acme());
    assertEquals(TemplateBuildService.State.READY, status.state());
    assertEquals(Optional.of(new TemplateEdit.Editing("dana", AT)), status.editing());
  }

  @Test
  void statusCarriesSavedAndEditingInToMapOnlyWhenPresent() throws Exception {
    var plainShell = incus(current("Stopped", "v1", ""), snapshots("v1"));
    var records = new TemplateBuild(locks(), projects(), () -> AT);
    var plainService =
        new TemplateBuildService(
            records,
            new WorkspaceTemplate(plainShell, plainShell, locks()),
            plainShell,
            who -> List.of(),
            e -> {},
            project -> {});
    var plainMap = plainService.status(acme()).toMap();
    assertFalse(plainMap.containsKey("saved_by"));
    assertFalse(plainMap.containsKey("saved_at"));
    assertFalse(plainMap.containsKey("note"));
    assertFalse(plainMap.containsKey("editing"));

    var editedJson =
        current(
            "Running",
            "v2",
            editingConfig(
                "dana",
                AT,
                ", \"user.sail.template.saved.by\": \"uday\","
                    + " \"user.sail.template.saved.at\": \"2026-11-17T09:15:00Z\","
                    + " \"user.sail.template.note\": \"added jq\""));
    var editedShell = incus(editedJson, snapshots("v1", "v2"));
    var editedService =
        new TemplateBuildService(
            records,
            new WorkspaceTemplate(editedShell, editedShell, locks()),
            editedShell,
            who -> List.of(),
            e -> {},
            project -> {});
    var editedStatus = editedService.status(acme());
    var editedMap = editedStatus.toMap();

    assertEquals(TemplateBuildService.State.READY, editedStatus.state());
    assertEquals("v2", editedMap.get("version"));
    assertEquals("uday", editedMap.get("saved_by"));
    assertEquals("2026-11-17T09:15:00Z", editedMap.get("saved_at"));
    assertEquals("added jq", editedMap.get("note"));
    assertEquals(Map.of("by", "dana", "since", "2026-11-17T09:00:00Z"), editedMap.get("editing"));
  }

  @Test
  void saveRestoresKeysAndTakesNoSnapshotWhenKeyWriteFails() {
    var shell =
        incus(current("Running", "v1", editingConfig("dana", AT, "")), snapshots("v1"))
            .onFail("incus config set acme--tmpl user.sail.template.current=v2", "disk full");

    assertThrows(
        IOException.class,
        () -> edit(shell, SAVED_AT).save("acme", "dana", "new change", who -> List.of()));

    assertFalse(shell.invocations().stream().anyMatch(c -> c.startsWith("incus snapshot create")));
    assertTrue(
        shell
            .arguments()
            .contains(
                List.of(
                    "incus",
                    "config",
                    "set",
                    "acme--tmpl",
                    "user.sail.template.current=v1",
                    "user.sail.template.saved.by=",
                    "user.sail.template.saved.at=",
                    "user.sail.template.note=",
                    "user.sail.template.editing.by=dana",
                    "user.sail.template.editing.since=2026-11-17T09:00:00Z",
                    "user.sail.template.editing.editors=")),
        String.join("\n", shell.invocations()));
  }

  @Test
  void dryRunTakesNoLock() throws Exception {
    var observer = incus(current("Stopped", "v1", ""), snapshots("v1"));
    var dryRun = new ShellExecutor(true);

    try (var held = ContainerConfig.hold(locks(), "acme--tmpl")) {
      var opened = edit(observer, dryRun, AT, () -> Long.MAX_VALUE).open("acme", "dana");
      assertEquals(new TemplateEdit.Opened(new TemplateEdit.Editing("dana", AT), false), opened);
    }
  }

  @Test
  void aFaultedMirrorRefusesOpenReentrySaveAndDiscardAndChangesNothing() {
    var mirror =
        """
        [{"name": "tank", "driver": "zfs", "config": {"source": "tank", "zfs.pool_name": "tank",
          "volatile.initial_source": "mirror=/dev/disk/by-id/wwn-0x5000c500a1b2c3d4-part5,/dev/disk/by-id/wwn-0x5000c500e5f6a7b8-part5"}}]
        """;
    var faulted =
        DeviceFixtures.read("handwritten-mirror-faulted.zpool-status.txt")
            .replace("devpool", "tank");
    var closed =
        incus(current("Stopped", "v1", ""), snapshots("v1"))
            .onOk("incus storage list --format json", mirror)
            .onOk("zpool status -P tank", faulted);
    var open =
        incus(current("Running", "v1", editingConfig("dana", AT, "")), snapshots("v1"))
            .onOk("incus storage list --format json", mirror)
            .onOk("zpool status -P tank", faulted);
    var stopped =
        incus(current("Stopped", "v1", editingConfig("dana", AT, "")), snapshots("v1"))
            .onOk("incus storage list --format json", mirror)
            .onOk("zpool status -P tank", faulted);
    var refusal =
        "Pool tank is FAULTED (/dev/disk/by-id/wwn-0x5000c500a1b2c3d4-part5 is UNAVAIL,"
            + " /dev/disk/by-id/wwn-0x5000c500e5f6a7b8-part5 is UNAVAIL), as zpool status says, so"
            + " no workspace or template is changed on it. See sudo zpool status tank.";

    for (Executable verb :
        List.<Executable>of(
            () -> edit(closed, AT).open("acme", "dana"),
            () -> edit(stopped, SAVED_AT).open("acme", "dana"),
            () -> edit(open, SAVED_AT).save("acme", "dana", "added tool", who -> List.of()),
            () -> edit(open, SAVED_AT).discard("acme"))) {
      assertEquals(refusal, assertThrows(IllegalStateException.class, verb).getMessage());
    }
    for (var shell : List.of(closed, open, stopped)) {
      assertEquals(
          List.of(),
          shell.arguments().stream()
              .filter(a -> a.getFirst().equals("incus"))
              .filter(
                  a -> List.of("start", "stop", "exec", "config", "snapshot").contains(a.get(1)))
              .filter(a -> !a.subList(1, 3).equals(List.of("snapshot", "list")))
              .toList());
    }
  }

  @Test
  void aSaveCutBetweenItsKeyWriteAndItsSnapshotIsStillAnEditThatSaveOrDiscardFinishes()
      throws Exception {
    var cut =
        current(
            "Stopped",
            "v2",
            ", \"user.sail.template.last\": \"v2\","
                + " \"user.sail.template.saved.by\": \"uday\","
                + " \"user.sail.template.saved.at\": \"2026-11-17T09:10:00Z\","
                + " \"user.sail.template.note\": \"added jq\"");
    var saving = incus(cut, snapshots("v1"));
    var discarding = incus(cut, snapshots("v1"));
    var reading = incus(cut, snapshots("v1"));

    assertEquals(
        "v3",
        edit(saving, SAVED_AT)
            .save("acme", "dana", "added jq", who -> List.of("ghp_" + who))
            .version());
    assertTrue(saving.invocations().contains("incus snapshot create acme--tmpl v3"));
    assertTrue(
        saving.inputs().contains("ghp_dana\nghp_uday\n"),
        "searched for the tokens of who saves and of who was saving: " + saving.inputs());
    assertEquals("v1", edit(discarding, SAVED_AT).discard("acme"));
    assertTrue(discarding.invocations().contains("incus snapshot restore acme--tmpl v1"));
    var status =
        new TemplateBuildService(
                new TemplateBuild(locks(), projects(), () -> AT),
                new WorkspaceTemplate(reading, reading, locks()),
                reading,
                who -> List.of(),
                e -> {},
                project -> {})
            .status(acme());
    assertEquals(Optional.empty(), status.current());
    assertEquals(Optional.empty(), status.saved(), "no version is current, so none is saved");
    assertEquals(
        "acme's template has a save that did not finish, so no edit is opened. Save it (sail"
            + " project template save acme --note \"<what changed>\") or discard it (sail project"
            + " template discard acme).",
        assertThrows(
                IllegalStateException.class, () -> edit(reading, SAVED_AT).open("acme", "uday"))
            .getMessage());
  }

  @ParameterizedTest
  @NullSource
  @ValueSource(strings = {"", "  "})
  void anEditIsOpenedAndSavedByAPersonNeverByACredentialThatNamesNone(String nobody) {
    var shell = incus(current("Running", "v1", editingConfig("dana", AT, "")), snapshots("v1"));
    var refusal = "A template is edited by a person, and this credential names none.";

    assertEquals(
        refusal,
        assertThrows(IllegalArgumentException.class, () -> edit(shell, AT).open("acme", nobody))
            .getMessage());
    assertEquals(
        refusal,
        assertThrows(
                IllegalArgumentException.class,
                () -> edit(shell, AT).save("acme", nobody, "added jq", who -> List.of()))
            .getMessage());
    assertEquals(List.of(), shell.invocations());
  }

  @Test
  void discardIsRefusedWhenTemplateHasNoSnapshots() {
    var shell = incus(current("Stopped", "v1", editingConfig("dana", AT, "")), "[]");

    var refused =
        assertThrows(IllegalStateException.class, () -> edit(shell, SAVED_AT).discard("acme"));

    assertEquals(
        "acme's template has no version snapshot to restore. Build it again: sail project template"
            + " build acme.",
        refused.getMessage());
  }

  @Test
  void unreadableTimestampsInEditOrSavedKeysReadAsEmpty() throws Exception {
    var bad =
        template(
            "Stopped",
            ", \"user.sail.template.editing.by\": \"dana\","
                + " \"user.sail.template.editing.since\": \"not-an-instant\","
                + " \"user.sail.template.saved.by\": \"uday\","
                + " \"user.sail.template.saved.at\": \"not-an-instant\","
                + " \"user.sail.template.note\": \"note\"");
    var instance = new BoxInstances(incus(bad, "[]")).named("acme--tmpl").orElseThrow();

    assertEquals(Optional.empty(), TemplateEdit.editingOf(instance));
    assertEquals(Optional.empty(), TemplateEdit.savedOf(instance));
  }

  private static int indexOf(List<String> calls, String needle) {
    for (var i = 0; i < calls.size(); i++) {
      if (calls.get(i).contains(needle)) {
        return i;
      }
    }
    return -1;
  }
}
