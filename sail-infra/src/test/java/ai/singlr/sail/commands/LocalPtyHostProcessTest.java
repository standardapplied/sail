/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.Main;
import ai.singlr.sail.engine.Child;
import ai.singlr.sail.pty.Account;
import ai.singlr.sail.pty.Locales;
import ai.singlr.sail.pty.PtyMessage;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * The local terminal host as the process a launchd agent runs: a JVM of its own, with an
 * environment as bare as a service's ({@code SHELL} naming no shell, no locale), {@code
 * SAIL_DATA_DIR} an empty directory, and {@code ssh}, {@code incus} and {@code systemctl} on its
 * {@code PATH} recording any call. The host runs from {@link LocalHostProcess}, the command's own
 * process shell in a home of the test's, started by a launcher that stands for its binary ({@link
 * #launcher}), so that a host can become another one; the client-mode routing runs the real {@link
 * Main} on a machine whose {@code ~/.sail/config.yaml} names a server. The home is made under
 * {@code /tmp}, since a macOS temporary directory leaves little of a socket path's room.
 */
class LocalPtyHostProcessTest {

  private Path root;
  private Path home;
  private Path data;
  private Path calls;
  private final Instant began = Instant.now();
  private final List<Run> started = new ArrayList<>();

  @BeforeEach
  void aMachine() throws IOException {
    root = Files.createTempDirectory(Path.of("/tmp"), "sail-lh");
    home = LocalPtyHostTest.at(root.resolve("home")).home();
    data = Files.createDirectories(root.resolve("data"));
    calls = root.resolve("calls");
    var bin = Files.createDirectories(root.resolve("bin"));
    for (var tool : List.of("ssh", "incus", "systemctl")) {
      var stand = bin.resolve(tool);
      Files.writeString(stand, "#!/bin/sh\necho \"$0 $*\" >> '" + calls + "'\nexit 1\n");
      Files.setPosixFilePermissions(stand, PosixFilePermissions.fromString("rwx------"));
    }
  }

  @AfterEach
  void leaveNothing() throws IOException, InterruptedException {
    for (var run : started) {
      run.process().descendants().forEach(ProcessHandle::destroyForcibly);
      run.process().destroyForcibly();
    }
    LocalPtyHostTest.startedSince(began).forEach(ProcessHandle::destroyForcibly);
    for (var run : started) {
      run.process().waitFor();
      assertTrue(run.reader().join(LocalPtyHostTest.STEP), "its output ended with it");
    }
    try (var left = Files.walk(root)) {
      for (var path : left.sorted(Comparator.reverseOrder()).toList()) {
        Files.deleteIfExists(path);
      }
    }
  }

  private Path socket() {
    return home.resolve(".sail").resolve("local").resolve("pty.sock");
  }

  /** A process this test started; its standard error, line by line, as {@code reader} reads it. */
  private record Run(Process process, BlockingQueue<String> said, Thread reader) {

    String awaitLine(String prefix) throws InterruptedException {
      while (true) {
        var line = said.poll(LocalPtyHostTest.STEP.toMillis(), TimeUnit.MILLISECONDS);
        if (line == null) {
          throw new AssertionError("no line starting '" + prefix + "' within the step");
        }
        if (line.startsWith(prefix)) {
          return line;
        }
      }
    }

    /** Its exit status, once it exits within the step, and every line it said. */
    List<String> ended() throws InterruptedException {
      assertTrue(
          process.waitFor(LocalPtyHostTest.STEP.toMillis(), TimeUnit.MILLISECONDS),
          "it exited within the step");
      reader.join(LocalPtyHostTest.STEP);
      var lines = new ArrayList<String>();
      said.drainTo(lines);
      return lines;
    }
  }

  /** The command line that runs {@code main} of {@code entry} with this machine's home. */
  private List<String> java(Class<?> entry) {
    return List.of(
        Path.of(System.getProperty("java.home"), "bin", "java").toString(),
        "--enable-native-access=ALL-UNNAMED",
        "-Duser.home=" + home,
        "-cp",
        System.getProperty("java.class.path"),
        entry.getName());
  }

  /** {@code main} of {@code entry} with {@code args}, in this machine's bare environment. */
  private Run run(Class<?> entry, String... args) throws IOException {
    var command = new ArrayList<>(java(entry));
    command.addAll(List.of(args));
    return run(command);
  }

  /**
   * A binary of this machine's terminal host, {@code name}: a launcher that answers {@code
   * --version} as a {@code sail} does, and otherwise says which binary it is and runs {@link
   * LocalHostProcess} in this machine's home as the process it is, naming itself as the host's
   * binary. The host stops by itself after {@code idle} with nothing to serve.
   */
  private Path launcher(String name, Duration idle) throws IOException {
    var launcher = root.resolve(name);
    Files.writeString(
        launcher,
        "#!/bin/sh\n[ \"$1\" = --version ] && exit 0\necho \"launched "
            + name
            + "\" >&2\nexec '"
            + String.join("' '", java(LocalHostProcess.class))
            + "' '"
            + home
            + "' \"$0\" "
            + idle.toMillis()
            + "\n");
    Files.setPosixFilePermissions(launcher, PosixFilePermissions.fromString("rwx------"));
    return launcher;
  }

  private Run run(List<String> command) throws IOException {
    var builder = new ProcessBuilder(command);
    var env = builder.environment();
    for (var locale : List.of("LANG", "LC_ALL", "LC_CTYPE")) {
      env.remove(locale);
    }
    env.put("HOME", home.toString());
    env.put("SHELL", "/nonexistent/shell");
    env.put("SAIL_DATA_DIR", data.toString());
    env.put("PATH", root.resolve("bin") + ":" + System.getenv("PATH"));
    builder.redirectInput(Child.NO_INPUT);
    builder.redirectErrorStream(true);
    var process = builder.start();
    var said = new LinkedBlockingQueue<String>();
    var run = new Run(process, said, Child.drain(process, said));
    started.add(run);
    return run;
  }

  private Run host() throws IOException {
    return run(List.of(launcher("sail", LocalPtyHost.IDLE).toString()));
  }

  private Path asking() {
    return socket().resolveSibling(LocalPtyHost.ASKING);
  }

  /** Scenario 12, and scenario 1 under a service's bare environment. */
  @Test
  void theLocalHostRunsASessionTouchingNoStoreIncusOrNetwork() throws Exception {
    var account = LocalPtyHostTest.at(home);
    var work = Files.createDirectories(root.resolve("work"));
    var host = host();
    assertEquals(
        "pty-host: serving " + account.name() + " at " + socket(),
        host.awaitLine("pty-host: serving"));

    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      client.open("here", work, List.of());
      client.attach("here");
      client.type(LocalPtyHostTest.Client.PROBE);
      assertEquals(
          "@42@" + account.shell() + " -l@" + work.toRealPath() + "@xterm-256color@UTF-8@",
          client.probed());
    }
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      client.open("environment", work, LocalPtyHostTest.Client.ENVIRONMENT);
      client.attach("environment");
      assertEquals(
          "@42@"
              + account.home()
              + "@"
              + account.name()
              + "@"
              + account.name()
              + "@"
              + account.shell()
              + "@"
              + (Locales.installed("C.UTF-8") ? "C.UTF-8" : "en_US.UTF-8")
              + "@",
          client.probed());

      assertEquals(List.of(), internetSockets(host.process().pid()), "no port, no connection");
      assertFalse(Files.exists(calls), "no ssh, incus or systemctl was run");
      try (var dataDir = Files.list(data)) {
        assertEquals(List.of(), dataDir.toList(), "the data directory stays empty");
      }
      try (var sail = Files.list(home.resolve(".sail"))) {
        assertEquals(
            List.of(home.resolve(".sail/local")),
            sail.toList(),
            "nothing but the local host's own directory");
      }
      try (var anywhere = Files.walk(root)) {
        assertEquals(
            List.of(),
            anywhere.filter(path -> path.getFileName().toString().contains(".db")).toList(),
            "no database file anywhere");
      }
    }

    var processes = host.process().descendants().toList();
    host.process().destroy();
    assertTrue(host.process().waitFor(LocalPtyHostTest.STEP.toMillis(), TimeUnit.MILLISECONDS));
    assertEquals(List.of(), processes.stream().filter(ProcessHandle::isAlive).toList());
    assertFalse(Files.exists(socket()), "a stopped host takes its socket with it");
  }

  /** Scenario 8, across two processes, as two launchd starts or a start by hand would be. */
  @Test
  void aSecondHostForTheSamePersonExitsSayingOneIsRunningAndLeavesTheFirstServing()
      throws Exception {
    var first = host();
    first.awaitLine("pty-host: serving");
    String boot;
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      boot = client.boot();
    }

    var secondHost = host();
    var second = secondHost.ended();

    assertEquals(1, secondHost.process().exitValue(), "the second exits 1");

    assertEquals(
        List.of(
            "launched sail",
            "A terminal host already serves "
                + Account.current().name()
                + " on this machine, at "
                + socket()
                + ": connect to it there, or stop it before starting another."),
        second);
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      assertEquals(boot, client.boot());
    }
    assertTrue(first.process().isAlive());
  }

  /** A shell that counts the lines it is typed, so its count is its own and no clock's. */
  private static final List<String> COUNTING =
      List.of("sh", "-c", "i=0; while read line; do i=$((i+1)); echo \"count-$i\"; done");

  private static List<String> lives(List<PtyMessage.SessionInfo> sessions) {
    return sessions.stream().map(info -> info.name() + " " + info.instanceId()).toList();
  }

  /** What is left of the host's directory. */
  private List<String> left() throws IOException {
    try (var entries = Files.list(socket().getParent())) {
      return entries.map(entry -> entry.getFileName().toString()).sorted().toList();
    }
  }

  /**
   * The fleet's check of a server's host ("a counting session ... outlives ... sail migrate"), of
   * this machine's: asked through the real {@code sail session handover}, the host becomes another
   * binary as the same process, the session is the same life under the same boot id, what it
   * printed replays, and its shell goes on counting where it was. A session opened after it sees
   * nothing of what the host was handed, and a {@code SIGTERM} stops the host it became as it
   * stopped the one it was.
   */
  @Test
  void aCountingShellKeepsCountingAcrossAHandoverAndWhatItPrintedReplays() throws Exception {
    var work = Files.createDirectories(root.resolve("work"));
    var next = launcher("next", LocalPtyHost.IDLE);
    var host = host();
    host.awaitLine("pty-host: serving");
    String boot;
    List<String> lives;
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      boot = client.boot();
      client.open("count", work, COUNTING);
      client.attach("count");
      client.type("\n");
      client.type("\n");
      client.awaitText("count-2");
      client.send(new PtyMessage.Detach());
      assertEquals(new PtyMessage.Ok(), client.answer(), "detached before the host is asked");
      lives = lives(client.list());
    }

    var asked =
        run(Main.class, "session", "handover", "--socket", asking().toString(), next.toString());

    assertEquals(
        List.of("This machine's terminal host is becoming " + next + ", with its sessions."),
        asked.ended());
    assertEquals(0, asked.process().exitValue());
    assertEquals("launched next", host.awaitLine("launched"));
    host.awaitLine("pty-host: serving");
    assertTrue(host.process().isAlive(), "the same process, another binary");
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      assertEquals(boot, client.boot(), "the same boot");
      assertEquals(lives, lives(client.list()), "the same life of the same session");
      client.attach("count");
      client.awaitText("count-1");
      client.awaitText("count-2");
      client.type("\n");
      client.awaitText("count-3");
    }
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      client.open(
          "after", work, List.of("sh", "-c", "echo \"@${SAIL_PTY_HANDED-none}@\"; exec cat"));
      client.attach("after");
      client.awaitText("@none@");
    }

    var processes = host.process().descendants().toList();
    host.process().destroy();
    assertTrue(host.process().waitFor(LocalPtyHostTest.STEP.toMillis(), TimeUnit.MILLISECONDS));
    assertEquals(143, host.process().exitValue(), "stopped by its SIGTERM");
    assertEquals(List.of(), processes.stream().filter(ProcessHandle::isAlive).toList());
    assertEquals(List.of(LocalPtyHost.LOCK), left());
    assertEquals("ACQUIRED", LockProbe.from(socket().resolveSibling(LocalPtyHost.LOCK)));
  }

  /**
   * Two sessions cross a handover, and cross back when it is asked again: the one that ends after
   * it reports the status its command exited with and leaves no process behind, and the other is
   * still its own life, with what it printed, two binaries later.
   */
  @Test
  void aHandoverCarriesEverySessionAndAnExitStatusAndAskedAgainCarriesThemOn() throws Exception {
    var work = Files.createDirectories(root.resolve("work"));
    var next = launcher("next", LocalPtyHost.IDLE);
    var host = host();
    host.awaitLine("pty-host: serving");
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      client.open("ends", work, List.of("sh", "-c", "echo up-ends; read x; exit 7"));
      client.open("stays", work, List.of("sh", "-c", "echo up-stays; exec cat"));
    }
    var shims = host.process().children().map(ProcessHandle::pid).toList();
    assertEquals(2, shims.size(), "each session's shim is the host's child");

    LocalPtyHandover.ask(asking(), next.toString());

    assertEquals("launched next", host.awaitLine("launched"));
    host.awaitLine("pty-host: serving");
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      client.attach("ends");
      client.awaitText("up-ends");
      client.type("\n");
      assertEquals("exited(7)", client.awaitEnding().reason());
    }
    var left = host.process().children().map(ProcessHandle::pid).toList();
    assertEquals(1, left.size(), "the ended session's shim was collected, not left a zombie");
    assertTrue(shims.contains(left.getFirst()), "the other session's shim is the one it was");

    LocalPtyHandover.ask(asking(), root.resolve("sail").toString());

    assertEquals("launched sail", host.awaitLine("launched"));
    host.awaitLine("pty-host: serving");
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      assertEquals(
          List.of("stays"), client.list().stream().map(PtyMessage.SessionInfo::name).toList());
      client.attach("stays");
      client.awaitText("up-stays");
      client.type("hello\n");
      client.awaitText("hello\r\nhello");
    }
    assertEquals(left, host.process().children().map(ProcessHandle::pid).toList());
  }

  /**
   * A binary that answers {@code --version} and that the system then will not run (a script with no
   * interpreter line, which only a shell runs): the host says so to whoever asked, starts its own
   * binary again as the same process, and serves the session it had, under the same boot id.
   */
  @Test
  void aBinaryTheSystemWillNotRunLeavesTheHostServingItsSessionAsItWas() throws Exception {
    var work = Files.createDirectories(root.resolve("work"));
    var host = host();
    host.awaitLine("pty-host: serving");
    String boot;
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      boot = client.boot();
      client.open("kept", work, List.of("sh", "-c", "echo up-kept; exec cat"));
    }
    var script = Files.writeString(root.resolve("no-interpreter"), "exit 0\n");
    Files.setPosixFilePermissions(script, PosixFilePermissions.fromString("rwx------"));

    var refused =
        assertThrows(IOException.class, () -> LocalPtyHandover.ask(asking(), script.toString()));

    assertEquals(
        "The system would not run "
            + script
            + " (errno 8). The terminal host started itself again, with its sessions.",
        refused.getMessage());
    assertEquals(
        "pty-host: not handed over to "
            + script
            + ": The system would not run "
            + script
            + " (errno 8).",
        host.awaitLine("pty-host: not handed over"));
    assertEquals("launched sail", host.awaitLine("launched"));
    host.awaitLine("pty-host: serving");
    try (var client = LocalPtyHostTest.Client.connect(socket())) {
      assertEquals(boot, client.boot());
      client.attach("kept");
      client.awaitText("up-kept");
      client.type("hello\n");
      client.awaitText("hello\r\nhello");
    }
  }

  /** The idle rule of the process: exit 0 by itself, its sockets gone and its lock free. */
  @Test
  void aHostWithNothingToServeForItsIdleTimeStopsByItselfWithExitZero() throws Exception {
    var host = run(List.of(launcher("sail", Duration.ofSeconds(1)).toString()));
    host.awaitLine("pty-host: serving");

    var said = host.ended();

    assertEquals(0, host.process().exitValue());
    assertEquals(List.of("pty-host: stopping, with no session and no client for 1 s"), said);
    assertEquals(List.of(LocalPtyHost.LOCK), left());
    assertEquals("ACQUIRED", LockProbe.from(socket().resolveSibling(LocalPtyHost.LOCK)));
  }

  /**
   * Scenario 10 through the real {@code sail}: on a machine whose client config names a server, the
   * pty verbs run here and nothing reaches {@code ssh}. The shim's refusal outside a host is said
   * as one sentence, not a stack trace, and the self-test, its local probe included, passes.
   */
  @Test
  void onAMachineWithAClientConfigThePtyVerbsRunHereAndSendNothingToTheServer() throws Exception {
    Files.writeString(
        Files.createDirectories(home.resolve(".sail")).resolve("config.yaml"),
        "host: server.invalid\n");

    var shim =
        run(Main.class, "_pty-child", "--exit", root.resolve("x.exit").toString(), "--", "true");
    assertEquals(
        List.of(
            "No terminal is named in SAIL_PTY_TERMINAL: the shim runs only as the pty host spawns"
                + " it."),
        shim.ended());
    assertEquals(1, shim.process().exitValue());

    var selftest = run(Main.class, "_pty-selftest");
    var said = selftest.ended();
    assertEquals(0, selftest.process().exitValue(), said.toString());
    assertTrue(said.contains("local-selftest: ok"), said.toString());
    assertEquals("handover-selftest: ok", said.getLast(), said.toString());

    assertFalse(Files.exists(calls), "nothing was sent to the server");
    try (var dataDir = Files.list(data)) {
      assertEquals(List.of(), dataDir.toList(), "the data directory stays empty");
    }
  }

  /**
   * The internet sockets {@code pid} holds: on Linux its descriptors matched against its network
   * namespace's tables, on macOS as {@code lsof} lists them.
   */
  private static List<String> internetSockets(long pid) throws Exception {
    var proc = Path.of("/proc", Long.toString(pid));
    if (!Files.isDirectory(proc)) {
      var lsof =
          Child.run(
              new ProcessBuilder("lsof", "-nP", "-a", "-p", Long.toString(pid), "-i"),
              "",
              LocalPtyHostTest.STEP);
      return lsof.stdout().lines().toList();
    }
    var inodes = new ArrayList<String>();
    var socket = Pattern.compile("socket:\\[(\\d+)]");
    try (var fds = Files.list(proc.resolve("fd"))) {
      for (var fd : fds.toList()) {
        try {
          var matcher = socket.matcher(Files.readSymbolicLink(fd).toString());
          if (matcher.matches()) {
            inodes.add(matcher.group(1));
          }
        } catch (IOException closedMeanwhile) {
          var unused = closedMeanwhile;
        }
      }
    }
    var held = new ArrayList<String>();
    for (var table : List.of("tcp", "tcp6", "udp", "udp6")) {
      for (var row :
          Files.readAllLines(proc.resolve("net").resolve(table)).stream().skip(1).toList()) {
        var columns = row.trim().split("\\s+");
        if (inodes.contains(columns[9])) {
          held.add(table + " " + row.trim());
        }
      }
    }
    return held;
  }
}
