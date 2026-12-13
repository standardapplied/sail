/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assumptions.assumeFalse;

import ai.singlr.sail.Sail;
import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;

class ProjectWorkspaceCommandTest {

  private static final WorkspaceTemplate.Template V1 =
      new WorkspaceTemplate.Template("acme", "acme--tmpl", "v1", "a1b2", "tank", true);

  @Test
  void aCreateSaysEachPhaseItTookInSeconds() {
    var created =
        new Workspaces.Created(
            "acme",
            "fix-login",
            "acme-fix-login",
            V1,
            new Workspaces.Timings(210L, 900, 300, 1410, Map.of()));

    assertEquals(
        "Created fix-login from v1 in 1.4 s (clone 0.2 s, start 0.9 s, ready 0.3 s)",
        ProjectWorkspaceCommand.createdLine(created));
  }

  @Test
  void eachLifecycleChangeSaysWhatItDid() {
    var started =
        new Workspaces.Changed(
            "acme",
            "fix-login",
            "acme-fix-login",
            Workspaces.Change.STARTED,
            new Workspaces.Timings(null, 350, 450, 800, Map.of()));

    assertEquals(
        "Started fix-login in 0.8 s (start 0.4 s, ready 0.5 s)",
        ProjectWorkspaceCommand.changedLine(started));
    assertEquals(
        List.of(
            "fix-login is already running; nothing was done.",
            "Stopped fix-login.",
            "fix-login is already stopped; nothing was done.",
            "Deleted fix-login (acme-fix-login)."),
        List.of(
                Workspaces.Change.ALREADY_RUNNING,
                Workspaces.Change.STOPPED,
                Workspaces.Change.ALREADY_STOPPED,
                Workspaces.Change.DELETED)
            .stream()
            .map(
                change ->
                    ProjectWorkspaceCommand.changedLine(
                        new Workspaces.Changed(
                            "acme", "fix-login", "acme-fix-login", change, null)))
            .toList());
  }

  @Test
  void theListIsATableWithItsDefaultWorkspaceFirst() {
    var listing =
        new Workspaces.Listing(
            "acme",
            List.of(
                new Workspaces.Row(
                    "main", "acme", "running", null, null, "10.0.0.2", null, null, null),
                new Workspaces.Row(
                    "fix-login",
                    "acme-fix-login",
                    "frozen",
                    "v1",
                    "2026-11-12T10:00:00.000Z",
                    null,
                    "fix-login",
                    "uday",
                    null)));

    assertEquals(
        List.of(
            "  NAME                     STATE       TEMPLATE  CREATED                  IPV4"
                + "             SPEC                     OWNER",
            "  main                     running     -         -                        10.0.0.2"
                + "         -                        -",
            "  fix-login                frozen      v1        2026-11-12T10:00:00.000Z -"
                + "                fix-login                uday"),
        ProjectWorkspaceCommand.lines(listing));
  }

  @Test
  void aTemplateBuildSaysWhetherItBuiltAnything() {
    assertEquals("Built acme's template v1 on tank (acme--tmpl).", WorkspaceVerbs.templateLine(V1));
    assertEquals(
        "acme's template v1 is current: it was built from the definition as it is, so nothing was"
            + " done.",
        WorkspaceVerbs.templateLine(
            new WorkspaceTemplate.Template("acme", "acme--tmpl", "v1", "a1b2", "tank", false)));
  }

  @Test
  void aCreateRefusesJsonWithADryRunBeforeItReadsAnything() {
    var ran = SailCli.run("project", "workspace", "create", "acme", "w", "--json", "--dry-run");

    assertEquals(1, ran.exit());
    assertTrue(ran.out().contains("--json and --dry-run cannot be combined"), ran.out());
  }

  @Test
  void theVerbsAreProjectCommands() {
    var project = new CommandLine(new Sail()).getSubcommands().get("project");

    assertEquals(
        List.of("create", "list", "shell", "start", "stop", "delete"),
        List.copyOf(project.getSubcommands().get("workspace").getSubcommands().keySet()));
    assertEquals(
        List.of("build", "edit", "save", "discard", "status"),
        List.copyOf(project.getSubcommands().get("template").getSubcommands().keySet()));
  }

  @Test
  void aDeleteAsksNamingTheWorkspaceItsInstanceAndTheWorkItLoses() {
    assertEquals(
        "Delete workspace fix-login of acme (instance acme-fix-login) and everything in it, its"
            + " uncommitted work included? This cannot be undone.",
        ProjectWorkspaceCommand.deletePrompt("acme", "fix-login"));
  }

  @Test
  void aDeleteRefusedForWhatItHoldsNamesACommandThatForcesItAsPrinted() {
    var printed = ProjectWorkspaceCommand.forcedDelete("acme", "fix-login").plain();
    var words = List.of(printed.split(" "));

    var parsed =
        new CommandLine(new Sail())
            .parseArgs(words.subList(1, words.size()).toArray(String[]::new));
    var delete = parsed.subcommand().subcommand().subcommand();

    assertEquals("sail project workspace delete acme fix-login --force", printed);
    assertEquals("delete", delete.commandSpec().name());
    assertEquals(
        List.of("acme", "fix-login"),
        delete.matchedPositionals().stream().map(p -> p.getValue().toString()).toList());
    assertTrue(delete.hasMatchedOption("--force"));
  }

  @Test
  void aDeleteThroughJsonNeedsYes() {
    var named = new ProjectWorkspaceCommand.Target();
    named.project = "acme";
    named.name = "fix-login";
    named.json = true;

    assertEquals(
        "--json requires --yes (nobody answers a prompt through JSON).",
        assertThrows(CliCommand.Refused.class, () -> ProjectWorkspaceCommand.confirm(false, named))
            .getMessage());
    ProjectWorkspaceCommand.confirm(true, named);
  }

  @Test
  void templateEditSaysBeforeTheShellWhetherItOpenedAnEditOrWhoseOpenEditItIsBackInAndSinceWhen() {
    var mark = new TemplateEdit.Editing("uday", Instant.parse("2026-11-17T09:00:00Z"));

    assertEquals(
        "Opened edit session on acme's template (acme--tmpl).",
        ProjectTemplateCommand.enteredLine("acme", "uday", new TemplateEdit.Opened(mark, false)));
    assertEquals(
        "Back in your edit session on acme's template (acme--tmpl), open since"
            + " 2026-11-17T09:00:00Z.",
        ProjectTemplateCommand.enteredLine("acme", "uday", new TemplateEdit.Opened(mark, true)));
    assertEquals(
        "Back in uday's edit session on acme's template (acme--tmpl), open since"
            + " 2026-11-17T09:00:00Z.",
        ProjectTemplateCommand.enteredLine("acme", "dana", new TemplateEdit.Opened(mark, true)));
  }

  /**
   * A save on the box searches the template for the tokens of everyone who typed in the edit, as
   * the server's saves do, from the roster this box holds: fail-closed, refused in the server's
   * words for one the roster no longer holds, whose tokens Sail cannot name; but never for the
   * saver, who has root on it already and may sign by their account on a box with no box person.
   */
  @Test
  void aSaveOnTheBoxSearchesEveryEditorsTokensAndRefusesOneTheRosterNoLongerHolds(@TempDir Path dir)
      throws Exception {
    var path = dir.resolve("sail.db");
    try (var db = Sqlite.open(path)) {
      new SchemaManager(db).migrate();
      Acting.system(
          () -> {
            var fdes = new FdeStore(db);
            var uday = fdes.add("uday", "Uday", "uday@x", "admin").id();
            fdes.logins().storeGit(uday, "github.com", "ghp_uday_token_00002");
            return fdes.add("dana", "Dana", "dana@x", "admin").id();
          });
    }
    try (var operations = OperationsFactory.open(path)) {
      var searched = ProjectTemplateCommand.searched(operations, "uday");

      assertEquals(List.of("ghp_uday_token_00002"), List.copyOf(searched.apply("uday")));
      assertEquals(List.of(), List.copyOf(searched.apply("dana")), "one who stored none has none");
      var refused = assertThrows(IllegalStateException.class, () -> searched.apply("erin"));
      assertEquals(
          List.of(
              "erin typed in this template and is no longer on this box's roster, so Sail cannot"
                  + " search it for their git tokens and does not save it.",
              Remedy.of(
                  "Discard the edit. A box admin can look in the template on the box before then,"
                      + " and remove what should not be kept.")),
          List.of(((Remedied) refused).reason(), ((Remedied) refused).remedy()));

      var byAccount = ProjectTemplateCommand.searched(operations, "ops");
      assertEquals(
          List.of(),
          List.copyOf(byAccount.apply("ops")),
          "the saver signing by their account, off the roster, is not refused: none of theirs");
      assertEquals(List.of("ghp_uday_token_00002"), List.copyOf(byAccount.apply("uday")));
      assertThrows(
          IllegalStateException.class,
          () -> byAccount.apply("erin"),
          "another editor off the roster still refuses the save");
    }
  }

  @Test
  void templateEditNextLinesNamePasteableSaveAndDiscardCommands() {
    var sudoLines = ProjectTemplateCommand.nextLines("acme", OperatorCommand.SUDO);
    assertEquals(
        List.of(
            "  Save your changes:    sudo sail project template save acme --note \"<what"
                + " changed>\"",
            "  Discard your changes: sudo sail project template discard acme"),
        sudoLines);
    var plainLines = ProjectTemplateCommand.nextLines("acme", OperatorCommand.PLAIN);
    assertEquals(
        List.of(
            "  Save your changes:    sail project template save acme --note \"<what changed>\"",
            "  Discard your changes: sail project template discard acme"),
        plainLines);

    var saveParsed =
        new CommandLine(new Sail())
            .parseArgs("project", "template", "save", "acme", "--note", "<what changed>")
            .subcommand()
            .subcommand()
            .subcommand();
    assertEquals("save", saveParsed.commandSpec().name());
    assertEquals("acme", saveParsed.matchedPositionalValue(0, ""));
    assertEquals("<what changed>", saveParsed.matchedOptionValue("--note", ""));

    var discardParsed =
        new CommandLine(new Sail())
            .parseArgs("project", "template", "discard", "acme")
            .subcommand()
            .subcommand()
            .subcommand();
    assertEquals("discard", discardParsed.commandSpec().name());
    assertEquals("acme", discardParsed.matchedPositionalValue(0, ""));
  }

  @Test
  void templateEditVerbsRefuseNonRootCallersNamingSudoCommand() {
    assumeFalse(SailPaths.isRoot(), "non-root refusal");

    var edit = SailCli.run("project", "template", "edit", "acme");
    assertEquals(1, edit.exit());
    assertTrue(
        edit.err()
            .contains("Root privileges required. Run with: sudo sail project template edit acme"),
        edit.err());

    var save = SailCli.run("project", "template", "save", "acme", "--note", "added jq");
    assertEquals(1, save.exit());
    assertTrue(
        save.err()
            .contains(
                "Root privileges required. Run with: sudo sail project template save acme --note"
                    + " 'added jq'"),
        save.err());

    var discard = SailCli.run("project", "template", "discard", "acme");
    assertEquals(1, discard.exit());
    assertTrue(
        discard
            .err()
            .contains(
                "Root privileges required. Run with: sudo sail project template discard acme"),
        discard.err());
  }

  @Test
  void templateStatusLinesShowVersionSavedFactsAndOpenEdit() {
    var at = Instant.parse("2026-11-17T09:00:00Z");
    var savedAt = Instant.parse("2026-11-17T09:15:00Z");
    var missing =
        new TemplateBuildService.Status(
            "acme",
            TemplateBuildService.State.MISSING,
            Optional.empty(),
            false,
            Optional.empty(),
            Optional.empty(),
            Optional.empty(),
            false,
            false,
            false,
            true);
    assertEquals(
        List.of("  Project:  acme", "  State:    missing", "  Version:  none"),
        ProjectTemplateCommand.statusLines(missing));

    var edited =
        new TemplateBuildService.Status(
            "acme",
            TemplateBuildService.State.READY,
            Optional.of(V1),
            true,
            Optional.empty(),
            Optional.of(new TemplateEdit.Editing("dana", at)),
            Optional.of(new TemplateEdit.Saved("uday", savedAt, "installed jq")),
            false,
            false,
            true,
            true);
    assertEquals(
        List.of(
            "  Project:  acme",
            "  State:    ready (stale)",
            "  Version:  v1",
            "  Saved:    by uday at 2026-11-17T09:15:00Z",
            "  Note:     installed jq",
            "  Editing:  by dana since 2026-11-17T09:00:00Z"),
        ProjectTemplateCommand.statusLines(edited));
  }
}
