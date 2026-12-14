/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static ai.singlr.sail.commands.PtyTranscript.awaitText;
import static ai.singlr.sail.commands.PtyTranscript.prologue;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.AbstractIncusIT;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SshIdentityProvisioner;
import ai.singlr.sail.engine.SshdKeepalive;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.store.SchemaManager;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

/**
 * {@code sail upgrade} as a box takes it. The box is an incus system container — systemd, root,
 * sshd — provisioned the real way by the release {@code .github/released-tag} pins, the oldest an
 * upgrade starts from, then upgraded with that release's own {@code sail upgrade --binary} to the
 * build under test: the install, the new binary's migrate walking the release's schema to this one
 * (archiving legacy tables), the {@code sail-api} restart and the pty host's live handoff, end to
 * end. The build under test runs from a staged path of its own, so host state that names the binary
 * it ran from shows.
 */
@Timeout(value = 8, unit = TimeUnit.MINUTES)
class UpgradeE2EIT extends AbstractIncusIT {

  private static final String BOX = "sail-it-upgrade";
  private static final String INSTALLED = "/usr/local/bin/sail";
  private static final String STAGED = "/root/staged/sail";
  private static final String NOT_SAIL = "/root/staged/not-sail";
  private static final String DB = "/var/lib/sail/sail.db";
  private static final String REHEARSAL = "/root/rehearsal";
  private static final String PROJECT = "harbor";
  private static final String SESSION = "e2e";
  private static final Pattern PID = Pattern.compile("pid=(\\d+)\\r?\\n");
  private static final Duration COMMAND_DEADLINE = Duration.ofMinutes(5);
  private static final List<String> SERVICES = List.of("sail-api", "sail-pty-host");
  private static final List<String> HOST_STATE =
      List.of(
          "/etc/systemd/system/sail-api.service",
          "/etc/systemd/system/sail-pty-host.service",
          "/var/lib/sail/host.yaml",
          SshIdentityProvisioner.DROP_IN,
          SshdKeepalive.DROP_IN.path());

  private static final String PROVISION_MAIN =
      """
      set -e
      install -d -m 700 /root/.sail
      printf 'storage_backend: dir\\nsync:\\n  handle: uday\\n' > /root/.sail/host.yaml
      sail server init
      sail host service install
      sail host ssh-identity
      sail fde add uday --role admin --email uday@example.dev
      sail migrate
      """;

  @Test
  void aBoxUpgradesToAnotherBuildKeepingItsDataServicesAndSessions() throws Exception {
    var binaries = NativeBinaries.requireOrSkip("the upgrade end to end");
    ensureIncusOrSkip();
    try {
      launchPrepared(BOX);
      UserUnitFixture.await(this::booted, "the box's systemd to finish booting");
      push(binaries.released(), INSTALLED);
      push(binaries.candidate(), STAGED);
      rootOk(PROVISION_MAIN);
      assertEquals(
          Integer.toString(NativeBinaries.FLOOR_SCHEMA),
          query("SELECT max(version) FROM schema_version"),
          "the release an upgrade starts from made this database");
      rootOk("sail project create " + PROJECT + " --image ubuntu/24.04");
      awaitListening("sail-api");
      var socket = ptyProxy();
      var pid = openSession(socket);
      rootOk(
          "install -d -m 700 "
              + REHEARSAL
              + " && sqlite3 "
              + DB
              + " '.backup "
              + REHEARSAL
              + "/sail.db'");
      aFileThatIsNotSailIsRefusedBeforeAnythingChanges(socket, pid);
      theStagedCandidateMayNotMigrateTheBoxItIsNotInstalledOn(socket, pid);

      var projects = query("SELECT name FROM projects ORDER BY name");
      var before = serviceStates();
      var upgraded = root(INSTALLED + " upgrade --binary " + STAGED);
      System.out.println(upgraded.stdout() + upgraded.stderr());
      assertEquals(0, upgraded.exitCode(), () -> upgraded.stdout() + upgraded.stderr() + journal());

      theCandidateIsInstalledAndMigratedTheDatabase(projects);
      bothServicesRestartedOnTheCandidate(before);
      theSessionLivesOnInTheSameProcessAndStillTakesInput(socket, pid);
      theDatabaseStaysSharedWithTheGateway();
      hostStateNamesTheInstalledBinary();
      upgradingAgainRestartsNothing();
      aRehearsalConvergesTheCopyAndTouchesNothingElse();
    } finally {
      deleteContainerQuietly(BOX);
    }
  }

  /** Opens the session whose child prints its pid and blocks on {@code read}; returns the pid. */
  private String openSession(Path socket) throws Exception {
    try (var client = UserUnitFixture.connect(socket)) {
      client.create(
          SESSION,
          List.of("sh", "-c", "echo pid=$$; while read -r line; do echo got=$line; done"),
          "/tmp",
          "",
          "",
          80,
          24);
      var channel = client.attach(SESSION, false);
      prologue(channel);
      return pidOf(channel);
    }
  }

  private void aFileThatIsNotSailIsRefusedBeforeAnythingChanges(Path socket, String pid)
      throws Exception {
    rootOk("printf 'not a binary\\n' > " + NOT_SAIL + " && chmod 755 " + NOT_SAIL);
    var installed = sha(INSTALLED);
    var services = serviceStates();

    var refused = root(INSTALLED + " upgrade --binary " + NOT_SAIL);

    assertNotEquals(0, refused.exitCode(), refused::stdout);
    assertTrue(refused.stderr().contains(NOT_SAIL), refused::stderr);
    assertEquals(installed, sha(INSTALLED), "the installed binary stays in place");
    assertEquals(services, serviceStates(), "nothing restarted");
    assertSessionAlive(socket, pid);
  }

  /**
   * The staged build's own migrate, run from where it was staged, is refused before it opens the
   * database: migrated by it, the database would lock the installed sail out, and host state must
   * keep naming the installed binary. The refusal says how to install it instead.
   */
  private void theStagedCandidateMayNotMigrateTheBoxItIsNotInstalledOn(Path socket, String pid)
      throws Exception {
    var hostState = hostState();
    var services = serviceStates();
    var stamped = query("SELECT applied_at FROM schema_version");

    var refused = root(STAGED + " migrate");

    assertNotEquals(0, refused.exitCode(), refused::stdout);
    assertTrue(
        refused.stderr().contains("sudo " + INSTALLED + " upgrade --binary " + STAGED),
        refused::stderr);
    assertEquals(
        stamped,
        query("SELECT applied_at FROM schema_version"),
        "the staged build opened the database");
    assertEquals(hostState, hostState(), "the staged candidate rewrote host state");
    assertEquals(services, serviceStates(), "the staged candidate restarted a service");
    assertSessionAlive(socket, pid);
  }

  private void theCandidateIsInstalledAndMigratedTheDatabase(String projects) throws Exception {
    assertEquals(ok(List.of(STAGED, "-V")), ok(List.of("sail", "-V")));
    assertEquals(sha(STAGED), sha(INSTALLED));
    assertEquals(
        Integer.toString(SchemaManager.CURRENT_VERSION),
        query("SELECT max(version) FROM schema_version"));
    assertEquals(
        projects, query("SELECT name FROM projects ORDER BY name"), "projects stay intact");
  }

  private void bothServicesRestartedOnTheCandidate(Map<String, String> before) throws Exception {
    var after = serviceStates();
    var candidate = sha(STAGED);
    for (var unit : SERVICES) {
      assertEquals("active", ok(List.of("systemctl", "is-active", unit)).strip(), unit);
      assertNotEquals(before.get(unit), after.get(unit), unit + " was not restarted");
      var pid = ok(List.of("systemctl", "show", "-p", "MainPID", "--value", unit)).strip();
      assertEquals(candidate, sha("/proc/" + pid + "/exe"), unit + " runs the candidate");
    }
    awaitListening("sail-api");
    var listed = ok(List.of("sail", "project", "list"));
    assertTrue(listed.contains(PROJECT), listed);
  }

  private void theSessionLivesOnInTheSameProcessAndStillTakesInput(Path socket, String pid)
      throws Exception {
    assertSessionAlive(socket, pid);
    try (var client = UserUnitFixture.connect(socket)) {
      var channel = client.attach(SESSION, true);
      prologue(channel);
      assertEquals(pid, pidOf(channel), "the ring replays across the upgrade");
      PtyWire.write(channel, new PtyMessage.Input(1, "ping\n".getBytes(StandardCharsets.UTF_8)));
      awaitText(channel, "got=ping");
    }
  }

  /** Every database file, its lock files included, is the sail group's to read and write. */
  private void theDatabaseStaysSharedWithTheGateway() throws Exception {
    for (var line : rootOk("stat -c '%n %G %a' " + DB + "*").lines().toList()) {
      assertTrue(line.endsWith(" sail 660"), line);
    }
    assertEquals("root:sail 640", rootOk("stat -c '%U:%G %a' /var/lib/sail/host.yaml").strip());
  }

  private void hostStateNamesTheInstalledBinary() throws Exception {
    assertTrue(
        ok(List.of("cat", "/etc/systemd/system/sail-pty-host.service"))
            .contains("ExecStart=" + INSTALLED + " _pty-host"));
    assertTrue(
        ok(List.of("cat", "/etc/systemd/system/sail-api.service"))
            .contains("ExecStart=" + INSTALLED + " server start"));
    var named = root("grep -rl " + STAGED + " /etc/systemd/system");
    assertEquals(1, named.exitCode(), () -> "host state names the staged candidate: " + named);
  }

  private void upgradingAgainRestartsNothing() throws Exception {
    var services = serviceStates();
    var installed = sha(INSTALLED);

    var again = rootOk("sail upgrade --binary " + STAGED);

    assertTrue(again.contains("Already up to date"), again);
    assertEquals(installed, sha(INSTALLED));
    assertEquals(services, serviceStates(), "a repeated upgrade restarted a service");
  }

  private void aRehearsalConvergesTheCopyAndTouchesNothingElse() throws Exception {
    var hostState = hostState();
    var services = serviceStates();
    var copy = REHEARSAL + "/sail.db";

    var rehearsed = rootOk("SAIL_DATA_DIR=" + REHEARSAL + " sail migrate");

    assertEquals(hostState, hostState(), "a rehearsal rewrote host state");
    assertEquals(services, serviceStates(), "a rehearsal restarted a service");
    assertTrue(rehearsed.contains("Rehearsal: migrated " + copy + " only"), rehearsed);
    assertEquals(
        Integer.toString(SchemaManager.CURRENT_VERSION),
        ok(List.of("sqlite3", copy, "SELECT max(version) FROM schema_version")).strip());
  }

  private void assertSessionAlive(Path socket, String pid) throws Exception {
    try (var client = UserUnitFixture.connect(socket)) {
      var session =
          client.list().stream()
              .filter(info -> info.name().equals(SESSION))
              .findFirst()
              .orElseThrow(() -> new AssertionError("no session '" + SESSION + "'" + journal()));
      assertTrue(session.live(), () -> "the session ended" + journal());
    }
    assertTrue(
        root("kill -0 " + pid).ok(), () -> "the session's child " + pid + " is gone" + journal());
  }

  private static String pidOf(SocketChannel channel) {
    var seen = awaitText(channel, "pid=");
    while (!PID.matcher(seen).find()) {
      seen += awaitText(channel, "\n");
    }
    var matcher = PID.matcher(seen);
    matcher.find();
    return matcher.group(1);
  }

  /**
   * The container's pty socket, offered on the runner through an incus proxy device so the test
   * speaks to the host as the box owner would.
   */
  private Path ptyProxy() throws Exception {
    var dir = Files.createDirectories(Path.of("target", "upgrade-e2e").toAbsolutePath());
    var socket = dir.resolve("pty.sock");
    Files.deleteIfExists(socket);
    var added =
        shell.exec(
            List.of(
                "incus",
                "config",
                "device",
                "add",
                BOX,
                "pty",
                "proxy",
                "listen=unix:" + socket,
                "connect=unix:/root/.sail/pty.sock",
                "bind=host",
                "uid=" + Files.getAttribute(dir, "unix:uid"),
                "gid=" + Files.getAttribute(dir, "unix:gid"),
                "mode=0600"));
    assertTrue(added.ok(), "could not proxy the pty socket: " + added.stderr());
    return socket;
  }

  /**
   * Whether the box's systemd has finished booting. Right after launch {@code systemctl} cannot yet
   * reach the manager and answers at once, so its {@code --wait} only waits once it is reachable.
   */
  private boolean booted() {
    try {
      var state = root("systemctl is-system-running --wait").stdout().strip();
      return state.equals("running") || state.equals("degraded");
    } catch (Exception e) {
      throw new AssertionError(e);
    }
  }

  /** Waits for the unit's current run to log that it is listening. */
  private void awaitListening(String unit) {
    UserUnitFixture.await(
        () -> {
          try {
            return root("journalctl -o cat --no-pager _SYSTEMD_INVOCATION_ID=$(systemctl show -p"
                    + " InvocationID --value "
                    + unit
                    + ") | grep -q listening")
                .ok();
          } catch (Exception e) {
            throw new AssertionError(e);
          }
        },
        unit + " to log that it is listening");
  }

  /** Each service's run: a restart changes both its invocation id and its start timestamp. */
  private Map<String, String> serviceStates() throws Exception {
    var states = new LinkedHashMap<String, String>();
    for (var unit : SERVICES) {
      states.put(
          unit,
          ok(List.of("systemctl", "show", "-p", "InvocationID", "-p", "ActiveEnterTimestamp", unit))
              .strip());
    }
    return states;
  }

  /** Each host-state file's modify and change times, mode and owner: any rewrite or chmod shows. */
  private String hostState() throws Exception {
    var command = new ArrayList<>(List.of("stat", "-c", "%n %y %z %a %U:%G"));
    command.addAll(HOST_STATE);
    return ok(command);
  }

  private String sha(String path) throws Exception {
    return ok(List.of("sha256sum", path)).split(" ")[0];
  }

  private String journal() {
    try {
      return "\n--- journal ---\n"
          + root("journalctl -o short-precise --no-pager -n 200 -u sail-api -u sail-pty-host")
              .stdout();
    } catch (Exception e) {
      return "\n(journal unavailable: " + e + ")";
    }
  }

  private void push(Path binary, String path) throws Exception {
    var pushed =
        shell.exec(
            List.of(
                "incus", "file", "push", "-p", "--mode", "0755", binary.toString(), BOX + path));
    assertTrue(pushed.ok(), "could not push " + binary + ": " + pushed.stderr());
  }

  private String query(String sql) throws Exception {
    return ok(List.of("sqlite3", "-cmd", ".timeout 10000", DB, sql)).strip();
  }

  private ShellExec.Result root(String script) throws Exception {
    return run(List.of("bash", "-c", script));
  }

  private String rootOk(String script) throws Exception {
    return ok(List.of("bash", "-c", script));
  }

  private String ok(List<String> argv) throws Exception {
    var result = run(argv);
    assertEquals(
        0,
        result.exitCode(),
        () -> String.join(" ", argv) + "\n" + result.stdout() + result.stderr());
    return result.stdout();
  }

  private ShellExec.Result run(List<String> argv) throws Exception {
    var command =
        new ArrayList<>(List.of("incus", "exec", BOX, "--env", "SAIL_NO_UPDATE_CHECK=1", "--"));
    command.addAll(argv);
    return shell.exec(command, null, COMMAND_DEADLINE);
  }
}
