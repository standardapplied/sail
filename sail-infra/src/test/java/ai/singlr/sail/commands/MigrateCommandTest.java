/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.engine.Apt;
import ai.singlr.sail.engine.HostProvisioner;
import ai.singlr.sail.engine.NeedrestartPolicy;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.PoolSource;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SshIdentityProvisioner;
import ai.singlr.sail.engine.SshdKeepalive;
import ai.singlr.sail.engine.SystemdServiceInstaller;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine.Help.Ansi;

class MigrateCommandTest {

  private static final Path INSTALLED = Path.of("/usr/local/bin/sail");
  private static final Path DB = Path.of("/var/lib/sail/sail.db");

  @TempDir Path tempDir;
  private Sqlite db;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(tempDir.resolve("test.db"));
  }

  @AfterEach
  void tearDown() {
    if (db != null) {
      db.close();
    }
  }

  @Test
  void aRehearsalMigratesOnlyTheCopyWhicheverBinaryRunsIt() {
    var copy = Path.of("/root/rehearsal/sail.db");
    var staged = Path.of("/tmp/sail-new");

    var scope =
        assertInstanceOf(
            MigrateCommand.Scope.DatabaseOnly.class,
            MigrateCommand.scope(true, copy, staged, Optional.of(INSTALLED)));

    assertTrue(scope.why().contains("Rehearsal: migrated " + copy + " only"), scope.why());
    assertTrue(scope.why().contains("not the provisioned /var/lib/sail"), scope.why());
  }

  @Test
  void theInstalledBinaryConvergesTheBox() {
    assertEquals(
        new MigrateCommand.Scope.Box(),
        MigrateCommand.scope(false, DB, INSTALLED, Optional.of(INSTALLED)));
  }

  @Test
  void aStagedBinaryIsRefusedAndToldHowToInstallOrRehearse() {
    var staged = Path.of("/tmp/sail-new");

    var scope =
        assertInstanceOf(
            MigrateCommand.Scope.Refused.class,
            MigrateCommand.scope(false, DB, staged, Optional.of(INSTALLED)));

    assertTrue(scope.why().contains("This is " + staged + ", not the installed " + INSTALLED));
    assertTrue(scope.why().contains("sudo " + INSTALLED + " upgrade --binary " + staged));
    assertTrue(scope.why().contains("SAIL_DATA_DIR=<copy> " + staged + " migrate"));
  }

  @Test
  void aBoxWithNothingInstalledMigratesItsDatabaseAndSaysHowToConvergeTheRest() {
    var scope =
        assertInstanceOf(
            MigrateCommand.Scope.DatabaseOnly.class,
            MigrateCommand.scope(false, DB, Path.of("/opt/sail"), Optional.empty()));

    assertTrue(scope.why().contains("host state left as is"), scope.why());
    assertTrue(scope.why().contains("No sail is installed at " + INSTALLED), scope.why());
  }

  @Test
  void aRefusedRunNeverOpensTheDatabase() {
    var fresh = tempDir.resolve("fresh/sail.db");
    var steps = new ArrayList<String>();

    var refused =
        assertThrows(
            IllegalStateException.class,
            () ->
                MigrateCommand.converge(
                    fresh,
                    true,
                    new MigrateCommand.Scope.Refused("staged"),
                    (db, json) -> steps.add("host")));

    assertEquals("staged", refused.getMessage());
    assertFalse(Files.exists(fresh.getParent()));
    assertTrue(steps.isEmpty());
  }

  @Test
  void aDatabaseOnlyRunCreatesTheSchemaAndLeavesTheHostAlone() {
    var copy = tempDir.resolve("copy/sail.db");
    var steps = new ArrayList<String>();

    var err =
        captureStderr(
            () ->
                MigrateCommand.converge(
                    copy,
                    true,
                    new MigrateCommand.Scope.DatabaseOnly("only the copy"),
                    (db, json) -> steps.add("host")));

    assertEquals(List.of(), steps);
    assertEquals("only the copy\n", err);
    try (var migrated = Sqlite.open(copy)) {
      assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(migrated).currentVersion());
      assertDoesNotThrow(() -> new ProjectStore(migrated).findByName("none"));
    }
  }

  @Test
  void aMigratedDatabaseHoldsNoProject() {
    var path = tempDir.resolve("empty/sail.db");

    MigrateCommand.converge(
        path, true, new MigrateCommand.Scope.DatabaseOnly(""), (db, json) -> {});
    MigrateCommand.converge(
        path, true, new MigrateCommand.Scope.DatabaseOnly(""), (db, json) -> {});

    try (var migrated = Sqlite.open(path)) {
      assertEquals(List.of(), new ProjectStore(migrated).list());
    }
  }

  @Test
  void aBoxRunPreparesTheDatabaseThenConvergesTheHost() {
    var steps = new ArrayList<String>();
    var path = tempDir.resolve("box/sail.db");

    MigrateCommand.converge(
        path,
        true,
        new MigrateCommand.Scope.Box(),
        (db, json) -> steps.add("host at v" + new SchemaManager(db).currentVersion()));

    assertEquals(List.of("host at v" + SchemaManager.CURRENT_VERSION), steps);
  }

  @Test
  void aReaderIsToldWhichDatabaseWasPreparedAtWhichSchemaAndNothingElse() {
    var path = tempDir.resolve("told/sail.db");

    var out =
        captureStdout(
            () ->
                MigrateCommand.converge(
                    path, false, new MigrateCommand.Scope.Box(), (db, json) -> {}));

    assertEquals(
        Ansi.AUTO.string(
                "  @|green ✓|@ Database: "
                    + path
                    + " @|faint (schema v"
                    + SchemaManager.CURRENT_VERSION
                    + ")|@")
            + "\n",
        out);
  }

  /**
   * A database the release before made is copied beside itself before its schema moves, and the
   * reader is told where the copy is (V8, rule 3); the copy holds the release before's schema.
   */
  @Test
  void aDatabaseTheReleaseBeforeMadeIsCopiedAndTheCopyNamed() throws Exception {
    var path = Files.createDirectories(tempDir.resolve("before")).resolve("sail.db");
    try (var before = Sqlite.open(path)) {
      new SchemaManager(before).migrate();
      before.execute("DROP INDEX idx_threads_template");
      before.execute("ALTER TABLE threads DROP COLUMN template");
      before.execute("DROP TABLE template_edits");
      before.execute(
          """
          CREATE TABLE template_edits (
              channel_id TEXT PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
              editor TEXT,
              since INTEGER NOT NULL,
              phase TEXT NOT NULL
                  CHECK (phase IN ('opening', 'open', 'saving', 'discarding', 'taking_over')),
              note TEXT,
              from_editor TEXT,
              from_since INTEGER,
              rested_at INTEGER,
              mark_by TEXT,
              mark_since INTEGER
          ) WITHOUT ROWID""");
      before.execute("DROP INDEX idx_channel_environments_project");
      before.execute("DROP TABLE channel_environments");
      before.execute(
          """
          CREATE TABLE channel_environments (
              channel_id TEXT PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
              project TEXT NOT NULL UNIQUE,
              shown TEXT,
              shown_seq INTEGER NOT NULL DEFAULT 0,
              template_current TEXT
          ) WITHOUT ROWID""");
      before.execute("DROP TABLE templates");
      before.execute("DROP INDEX idx_thread_computers_present");
      before.execute("ALTER TABLE thread_computers DROP COLUMN pin_local");
      before.execute("ALTER TABLE thread_computers DROP COLUMN keep_alive");
      before.execute("ALTER TABLE threads DROP COLUMN auto_title");
      before.execute("DROP INDEX idx_inbox_items_thread");
      before.execute("ALTER TABLE routine_runs DROP COLUMN woke_at");
      before.execute("ALTER TABLE fdes DROP COLUMN last_active_at");
      before.execute("ALTER TABLE messages DROP COLUMN refs_json");
      before.execute("ALTER TABLE thread_computers DROP COLUMN changed_files");
      before.execute("ALTER TABLE thread_turns DROP COLUMN doing");
      before.execute("ALTER TABLE thread_agents DROP COLUMN agent_kind");
      before.execute("ALTER TABLE threads DROP COLUMN cross_channel_scope");
      before.execute("DROP TABLE person_devices");
      before.execute("DROP TABLE skill_versions");
      before.execute("DROP TABLE connectors");
      before.execute("DROP TABLE connector_oauth_apps");
      before.execute("DROP TRIGGER messages_fts_au");
      before.execute("DROP TRIGGER messages_fts_ad");
      before.execute("DROP TRIGGER messages_fts_ai");
      before.execute("DROP TABLE messages_fts");
      before.execute("DROP VIEW messages_fts_source");
      before.execute("DROP TABLE messages_fts_map");
      before.execute("DROP TRIGGER threads_fts_au");
      before.execute("DROP TRIGGER threads_fts_ad");
      before.execute("DROP TRIGGER threads_fts_ai");
      before.execute("DROP TABLE threads_fts");
      before.execute("DROP VIEW threads_fts_source");
      before.execute("DROP TABLE threads_fts_map");
      before.execute("DROP INDEX idx_chat_sessions_thread_agent");
      before.execute(
          "CREATE UNIQUE INDEX idx_chat_sessions_thread_harness"
              + " ON chat_sessions(thread_id, harness)"
              + " WHERE thread_id IS NOT NULL AND ended_at IS NULL");
      before.execute("ALTER TABLE chat_sessions DROP COLUMN owner_agent");
      before.execute("ALTER TABLE catalog DROP COLUMN agents_paused");
      before.execute("DROP INDEX idx_routines_thread");
      before.execute("DROP INDEX idx_inbox_items_agent_paused");
      before.execute("DROP TABLE routine_channel_grants");
      before.execute("ALTER TABLE inbox_items DROP COLUMN detail");
      before.execute("ALTER TABLE routine_runs DROP COLUMN billing_source");
      before.execute("ALTER TABLE thread_turns DROP COLUMN billing_source");
      before.execute("DROP TABLE person_agent_auth");
      before.execute("DROP TABLE thread_queue_actions");
      before.execute("ALTER TABLE thread_agents DROP COLUMN priority_at");
      before.execute("ALTER TABLE messages DROP COLUMN directed");
      before.execute("DROP TABLE routine_triggers");
      before.execute("ALTER TABLE catalog DROP COLUMN daily_budget_cents");
      before.execute("DROP TABLE agent_wakes");
      before.execute("ALTER TABLE catalog DROP COLUMN rl_opt_in");
      before.execute("ALTER TABLE catalog DROP COLUMN cloak_default");
      before.execute("ALTER TABLE thread_turns DROP COLUMN wake_id");
      before.execute("DROP INDEX idx_threads_parent");
      before.execute("ALTER TABLE threads DROP COLUMN cloak_override");
      before.execute("ALTER TABLE threads DROP COLUMN spawn_depth");
      before.execute("ALTER TABLE threads DROP COLUMN parent_thread_id");
      before.execute("DROP INDEX idx_thread_tasks_needs");
      before.execute("DROP INDEX idx_threads_open_ask");
      before.execute("ALTER TABLE threads DROP COLUMN open_ask_to");
      before.execute("ALTER TABLE thread_reads DROP COLUMN done_at");
      before.execute("ALTER TABLE channel_members DROP COLUMN pinned_at");
      before.execute("ALTER TABLE channel_members DROP COLUMN pinned");
      before.execute("ALTER TABLE channel_members DROP COLUMN notifications");
      before.execute("DROP INDEX idx_channels_active_name");
      before.execute("ALTER TABLE channels DROP COLUMN archived_at");
      before.execute("DROP TABLE terminal_session_titles");
      before.execute("ALTER TABLE catalog DROP COLUMN logo_etag");
      before.execute("ALTER TABLE catalog DROP COLUMN logo");
      before.execute("DROP TABLE thread_checkpoints");
      before.execute("DROP TABLE channel_integrations");
      before.execute("DROP TABLE channel_skills");
      before.execute("DROP TABLE integrations");
      before.execute("DROP TABLE skills");
      before.execute("DROP TABLE company_seeds");
      before.execute("DROP TABLE routine_runs");
      before.execute("DROP TABLE routines");
      before.execute("ALTER TABLE channels DROP COLUMN agents_paused");
      before.execute("ALTER TABLE thread_computers DROP COLUMN runner_id");
      before.execute("DROP INDEX idx_runners_owner");
      before.execute("DROP INDEX idx_runners_kind_status");
      before.execute("DROP TABLE runners");
      before.execute("DROP INDEX idx_thread_computers_up");
      before.execute("DROP INDEX idx_thread_tasks_open_claimant");
      before.execute("DROP INDEX idx_thread_tasks_open_accountable");
      before.execute("DROP INDEX idx_thread_tasks_global_board");
      before.execute("ALTER TABLE thread_computers DROP COLUMN ended_reason");
      before.execute("ALTER TABLE thread_computers DROP COLUMN ended_verb");
      before.execute("ALTER TABLE catalog DROP COLUMN name");
      before.execute("UPDATE schema_version SET version = 1023");
    }

    var out =
        captureStdout(
            () ->
                MigrateCommand.converge(
                    path, false, new MigrateCommand.Scope.Box(), (db, json) -> {}));

    List<Path> copies;
    try (var listed = Files.list(path.getParent())) {
      copies =
          listed
              .filter(file -> file.getFileName().toString().startsWith("sail-schema-1023-"))
              .toList();
    }
    assertEquals(1, copies.size(), copies::toString);
    assertTrue(
        out.startsWith(Ansi.AUTO.string(MigrateCommand.copied(copies.getFirst())) + "\n"), out);
    assertEquals(
        "  @|green ✓|@ Copied the database to "
            + copies.getFirst()
            + " before moving its schema: restored with the release before, it is the way back.",
        MigrateCommand.copied(copies.getFirst()));
    try (var copy = Sqlite.open(copies.getFirst())) {
      assertEquals(1023, new SchemaManager(copy).currentVersion());
    }
  }

  @Test
  void aDatabaseOfAnotherReleaseIsRefusedAndTheHostIsLeftAlone() {
    var path = tempDir.resolve("old/sail.db");
    try (var old = Sqlite.open(Files.createDirectories(path.getParent()).resolve("sail.db"))) {
      old.execute(
          "CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL)");
      old.execute("INSERT INTO schema_version (version, applied_at) VALUES (244, 'staged')");
    } catch (Exception e) {
      throw new IllegalStateException(e);
    }
    var steps = new ArrayList<String>();

    var refused =
        assertThrows(
            Remedied.State.class,
            () ->
                MigrateCommand.converge(
                    path, true, new MigrateCommand.Scope.Box(), (db, json) -> steps.add("host")));

    assertEquals(List.of(Remedy.sail("init")), refused.remedy().commands());
    assertEquals(List.of(), steps);
  }

  private static String captureStderr(Runnable action) {
    var err = new ByteArrayOutputStream();
    var original = System.err;
    System.setErr(new PrintStream(err, true, StandardCharsets.UTF_8));
    try {
      action.run();
    } finally {
      System.setErr(original);
    }
    return err.toString(StandardCharsets.UTF_8);
  }

  @Test
  void ensurePtyHostServiceInstallsOnlyOnAProvisionedHost(@TempDir Path home) {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var binary = Path.of("/usr/local/bin/sail");

    MigrateCommand.ensurePtyHostService(
        false, shell, SystemdServiceInstaller.Mode.USER, home, binary, true);
    assertTrue(shell.invocations().isEmpty(), "no systemctl where the box has no api service");
    assertFalse(Files.exists(home.resolve(".sail/services/sail-pty-host.service")));

    MigrateCommand.ensurePtyHostService(
        true, shell, SystemdServiceInstaller.Mode.USER, home, binary, true);
    assertTrue(
        Files.exists(home.resolve(".sail/services/sail-pty-host.service")),
        "a provisioned host gets the pty-host unit");
    assertTrue(
        shell.invocations().stream()
            .anyMatch(c -> c.contains("systemctl --user restart sail-pty-host.service")),
        "and it is enabled and (re)started so the upgraded binary takes effect");
  }

  private static String captureStdout(Runnable action) {
    var out = new ByteArrayOutputStream();
    var original = System.out;
    System.setOut(new PrintStream(out, true, StandardCharsets.UTF_8));
    try {
      action.run();
    } finally {
      System.setOut(original);
    }
    return out.toString(StandardCharsets.UTF_8);
  }

  @Test
  void migrateWritesEveryHostDropInAsRootAndLeavesACurrentOneAlone(@TempDir Path fsRoot)
      throws Exception {
    var sshd = fsRoot.resolve("etc/ssh/sshd_config.d/10-sail.conf");
    var needrestart = fsRoot.resolve("etc/needrestart/conf.d/50-sail.conf");
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));

    MigrateCommand.ensureHostDropIns(false, shell, fsRoot, false);
    assertEquals(List.of(), shell.arguments(), "a non-root migrate never touches /etc");

    var out = captureStdout(() -> MigrateCommand.ensureHostDropIns(true, shell, fsRoot, false));
    assertEquals(
        List.of(
            SshdKeepalive.DROP_IN.installCommand(sshd.toString()),
            NeedrestartPolicy.DROP_IN.installCommand(needrestart.toString())),
        shell.arguments());
    assertEquals("  ✓ sshd keepalive drop-in written\n  ✓ needrestart policy written\n", out);

    Files.createDirectories(sshd.getParent());
    Files.writeString(sshd, SshdKeepalive.DROP_IN.content());
    Files.createDirectories(needrestart.getParent());
    Files.writeString(needrestart, NeedrestartPolicy.DROP_IN.content());
    MigrateCommand.ensureHostDropIns(true, shell, fsRoot, true);
    assertEquals(2, shell.arguments().size(), "drop-ins already current are left alone");
  }

  @Test
  void aMainWhoseSailApiReadsASharedDataDirPointsThePtyHostThereTooOnce(@TempDir Path fsRoot)
      throws Exception {
    var content = "[Service]\nEnvironment=SAIL_DATA_DIR=/var/lib/sail\nUMask=0007\n";
    var apis = fsRoot.resolve("etc/systemd/system/sail-api.service.d/10-sail-data-dir.conf");
    var ptys = fsRoot.resolve("etc/systemd/system/sail-pty-host.service.d/10-sail-data-dir.conf");
    Files.createDirectories(apis.getParent());
    Files.writeString(apis, content);
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));

    var out = captureStdout(() -> MigrateCommand.ensureHostDropIns(true, shell, fsRoot, false));

    assertEquals(
        SshIdentityProvisioner.ptyHostDataDir(content).installCommand(ptys.toString()),
        shell.arguments().getLast(),
        "the pty host gets sail-api's bytes");
    assertTrue(
        out.endsWith("  ✓ Point the pty session host at the shared data directory written\n"), out);

    Files.createDirectories(ptys.getParent());
    Files.writeString(ptys, content);
    MigrateCommand.ensureHostDropIns(true, shell, fsRoot, true);
    assertEquals(
        1,
        shell.invocations().stream().filter(command -> command.contains("sail-pty-host")).count(),
        "a pty host already pointed there is left alone");
  }

  @Test
  void aDropInThatCannotBeWrittenWarnsAndTheNextIsStillWritten(@TempDir Path fsRoot) {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("sshd_config.d", "read-only file system");

    var out = captureStdout(() -> MigrateCommand.ensureHostDropIns(true, shell, fsRoot, false));

    assertEquals(
        "  ⚠ Failed to install "
            + fsRoot.resolve("etc/ssh/sshd_config.d/10-sail.conf")
            + ": read-only file system\n  ✓ needrestart policy written\n",
        out);
    assertEquals(2, shell.arguments().size());
  }

  @Test
  void migrateHoldsAnUnheldIncusOnceAndSaysSoOnlyThatTime() {
    var shell =
        new ScriptedShellExecutor()
            .onceOnOk("dpkg-query -W", "incus install installed\nincus-client install installed\n")
            .onOk("dpkg-query", "incus hold installed\nincus-client hold installed\n")
            .onOk("apt-mark");

    MigrateCommand.ensureIncusHold(false, shell, false, OperatorCommand.SUDO);
    assertEquals(List.of(), shell.invocations(), "a non-root migrate holds nothing");

    var first =
        captureStdout(
            () -> MigrateCommand.ensureIncusHold(true, shell, false, OperatorCommand.SUDO));
    var second =
        captureStdout(
            () -> MigrateCommand.ensureIncusHold(true, shell, false, OperatorCommand.SUDO));

    assertEquals("  ✓ incus held (sudo sail host incus upgrade moves it)\n", first);
    assertEquals("", second);
    assertEquals(
        List.of(String.join(" ", Apt.HOLD) + " incus incus-client"),
        shell.invocations().stream().filter(command -> command.contains("apt-mark")).toList());
  }

  @Test
  void aHoldThatFailsWarnsWithTheRerun() {
    var shell =
        new ScriptedShellExecutor()
            .onOk("dpkg-query", "incus install installed\n")
            .onFail("apt-mark", "E: Could not get lock /var/lib/dpkg/lock");

    var out =
        captureStdout(
            () -> MigrateCommand.ensureIncusHold(true, shell, false, OperatorCommand.PLAIN));
    var quiet =
        captureStdout(
            () -> MigrateCommand.ensureIncusHold(true, shell, true, OperatorCommand.PLAIN));

    assertEquals(
        "  ⚠ apt-mark hold incus failed: E: Could not get lock /var/lib/dpkg/lock. Run 'sail"
            + " migrate' again to hold Incus.\n",
        out);
    assertEquals("", quiet);
  }

  @Test
  void initAndMigrateWriteTheSameNeedrestartPolicy(@TempDir Path dir) throws Exception {
    var provisioning =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus storage list", "[{\"name\": \"devpool\", \"driver\": \"dir\"}]")
            .onOk(
                "incus image list local:",
                "[{\"fingerprint\": \"990054afd627\", \"type\": \"container\","
                    + " \"aliases\": [{\"name\": \"ubuntu-24.04\"}]}]");
    new HostProvisioner(provisioning, null, OperatorCommand.SUDO)
        .provision(
            new PoolSource.Dir(),
            "devpool",
            "incusbr0",
            null,
            65536,
            dir.resolve("host.yaml"),
            dir.resolve("db"));
    var migrating = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    MigrateCommand.ensureHostDropIns(true, migrating, dir, true);

    var byInit = NeedrestartPolicy.DROP_IN.installCommand(NeedrestartPolicy.DROP_IN.path());
    assertTrue(provisioning.arguments().contains(byInit), provisioning.invocations().toString());
    var byMigrate = migrating.arguments().getLast();
    assertEquals(byInit.subList(0, 5), byMigrate.subList(0, 5), "the same script and bytes");
    assertEquals(
        dir.resolve(NeedrestartPolicy.DROP_IN.path().substring(1)).toString(), byMigrate.get(5));
  }
}
