/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.AgentUnit;
import ai.singlr.sail.engine.ContainerSailSetup;
import ai.singlr.sail.engine.ReportLines;
import ai.singlr.sail.engine.RunPlace;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.stream.Collectors;

/**
 * A project container, and the host's systemd beside it, as the launch, watch and stop machinery
 * sees them through {@link ShellExec}: files that are written can be read back, an agent unit that
 * was started is active until it exits or is killed, and git answers for the spec's repos. The
 * project's container and each spec's workspace that exists (made by a create, or held by a run the
 * test records) answer, a workspace with its keys as a create gives them, and no other instance
 * does, so a lane addressed to a place that does not exist fails as on a box; their files are one
 * tree, as a loop that runs one spec at a time never tells them apart. It stands in for the shell
 * only — every sail class that talks to a container runs for real against it.
 */
final class FakeContainer implements ShellExec {

  private static final String SERVICE_SUFFIX = ".service";
  private static final String WATCH_UNIT_PREFIX = "sail-watch-";

  private final String project;
  private final Set<String> instances = ConcurrentHashMap.newKeySet();
  private final Map<String, String> files = new ConcurrentHashMap<>();
  private final Map<String, String> modes = new ConcurrentHashMap<>();
  private final Map<String, Agent> agents = new ConcurrentHashMap<>();
  private final List<String> launched = new CopyOnWriteArrayList<>();
  private final List<List<String>> commands = new CopyOnWriteArrayList<>();
  private final Map<String, String> dirty = new ConcurrentHashMap<>();
  private final List<String> commits = new CopyOnWriteArrayList<>();
  private final Set<String> watchers = ConcurrentHashMap.newKeySet();
  private final AtomicInteger pids = new AtomicInteger(1000);
  private final AtomicInteger starts = new AtomicInteger(5000);
  private volatile String branch = "feat/test";
  private volatile boolean running = true;
  private volatile boolean survivesKill;
  private volatile boolean unreachable;
  private volatile boolean refusesKill;
  private volatile boolean managerDown;
  private volatile String gitFailure;
  private volatile String gitFailingVerb;
  private volatile Runnable beforeGit = () -> {};
  private volatile String hookedFragment = "";
  private volatile Runnable hooked = () -> {};
  private final AtomicReference<Runnable> afterAliveProbe = new AtomicReference<>();
  private final AtomicReference<Runnable> afterSigterm = new AtomicReference<>();
  private volatile boolean undeliverable;
  private volatile String failingFragment = "";
  private volatile String failingWith = "";

  private final class Agent {
    private final int pid;
    private final int start = starts.incrementAndGet();
    private final Map<String, String> environment;
    private volatile boolean alive = true;
    private volatile int exitCode;

    private Agent(int pid, Map<String, String> environment) {
      this.pid = pid;
      this.environment = environment;
    }

    /** Its {@code /proc/<pid>/stat}, which says when it started. */
    private String stat() {
      return pid + " (bash) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 " + start + " 0 0";
    }
  }

  FakeContainer(String project) {
    this.project = project;
    instances.add(project);
  }

  /** Spec {@code specId}'s workspace exists, as a create made it. */
  void holds(String specId) {
    instances.add(RunPlace.of(project, specId).instance());
  }

  /** Instance {@code instance} exists in this container fake. */
  void holdsInstance(String instance) {
    instances.add(instance);
  }

  /** Instance {@code instance} is no longer running or reachable in this container fake. */
  void dropsInstance(String instance) {
    instances.remove(instance);
  }

  /** The workspace an {@code incus copy} argv, {@code copy}, made exists. */
  void made(List<String> copy) {
    instances.add(copy.get(3));
  }

  /**
   * A person's terminal opened on a spec's conversation: its pid file names a live process, whose
   * start is recorded beside it.
   */
  void terminalOpened() {
    var terminal = new Agent(pids.incrementAndGet(), Map.of());
    agents.put("terminal", terminal);
    files.put(AgentUnit.TERMINAL.pidPath(), String.valueOf(terminal.pid));
    files.put(AgentUnit.TERMINAL.startPath(), terminal.stat());
  }

  /** Whether the terminal opened on a spec's conversation still runs. */
  boolean terminalOpen() {
    var terminal = agents.get("terminal");
    return terminal != null && terminal.alive;
  }

  /** The person closed the terminal. */
  void terminalClosed() {
    var terminal = agents.get("terminal");
    if (terminal != null) {
      terminal.alive = false;
    }
  }

  /** The agent of {@code runId} started: its unit is active and its pid file names it. */
  void started(String runId) {
    started(runId, AgentUnit.forRun(runId).pidPath());
  }

  /** The agent of {@code runId} started, its pid file at {@code pidPath}. */
  void started(String runId, String pidPath) {
    var agent = new Agent(pids.incrementAndGet(), readLaunchEnv(runId));
    agents.put(runId, agent);
    launched.add(runId);
    files.put(pidPath, String.valueOf(agent.pid));
  }

  /**
   * The process of {@code runId} started under the wrapper of a process over pipes: its start
   * recorded beside its pid file at {@code pidPath}, as {@code ContainerAgentProcess} records it.
   */
  void startedUnderTheWrapper(String runId, String pidPath) {
    started(runId, pidPath);
    files.put(AgentUnit.startPath(pidPath), agents.get(runId).stat());
  }

  /**
   * The box was restarted, and gave the pid of {@code runId}'s process, which went with it, to
   * another process of the person: one that started later, alive. Returns that process's name.
   */
  String pidReused(String runId) {
    var left = agents.get(runId);
    left.alive = false;
    var name = "after-" + runId;
    agents.put(name, new Agent(left.pid, Map.of()));
    return name;
  }

  /**
   * What the wrapper of {@code runId}'s launch does before its agent starts: its launch.env read
   * into the agent's environment, one line each, and removed.
   */
  private Map<String, String> readLaunchEnv(String runId) {
    return takeLaunchEnv(AgentUnit.forRun(runId).launchEnvPath());
  }

  /** The launch file at {@code path} read as a wrapper reads it, one line each, and removed. */
  Map<String, String> takeLaunchEnv(String path) {
    var lines = files.remove(path);
    modes.remove(path);
    var environment = new LinkedHashMap<String, String>();
    if (lines != null) {
      lines
          .lines()
          .forEach(
              line ->
                  environment.put(
                      line.substring(0, line.indexOf('=')), line.substring(line.indexOf('=') + 1)));
    }
    return Map.copyOf(environment);
  }

  /** The environment {@code runId}'s agent started with, from its launch.env. */
  Map<String, String> environmentOf(String runId) {
    return agents.get(runId).environment;
  }

  /**
   * The agent of {@code runId} exited on its own, having written {@code log}; one that never wrote
   * its pid file was never an agent here.
   */
  void exited(String runId, String log, int exitCode) {
    files.put(AgentUnit.forRun(runId).logPath(), log);
    var agent = agents.get(runId);
    if (agent != null) {
      agent.exitCode = exitCode;
      agent.alive = false;
    }
  }

  /** The agent of {@code runId} wrote {@code log} and is still running. */
  void wrote(String runId, String log) {
    files.put(AgentUnit.forRun(runId).logPath(), log);
  }

  /** Every script run in the container that contains {@code fragment} fails with {@code why}. */
  void failing(String fragment, String why) {
    this.failingFragment = fragment;
    this.failingWith = why;
  }

  /** Something in the container — the agent, say — wrote {@code content} to {@code path}. */
  void wroteFile(String path, String content) {
    files.put(path, content);
  }

  /** Something in the container removed the file at {@code path}. */
  void lost(String path) {
    remove(path);
  }

  /** The paths of the files the container holds under {@code folder}, in order. */
  List<String> filesUnder(String folder) {
    return files.keySet().stream().filter(path -> path.startsWith(folder + "/")).sorted().toList();
  }

  /** The mode the file at {@code path} was pushed with, as the push's flag wrote it. */
  String mode(String path) {
    return modes.get(path);
  }

  /** Whether a watcher process for {@code runId} is running on the host. */
  boolean watched(String runId) {
    return watchers.contains(runId);
  }

  /** The watcher of {@code runId} is gone: its watch ended, or it died. */
  void watcherGone(String runId) {
    watchers.remove(runId);
  }

  /** The pid of {@code runId}'s agent, as its pid file names it. */
  String pidOf(String runId) {
    return String.valueOf(agents.get(runId).pid);
  }

  boolean alive(String runId) {
    var agent = agents.get(runId);
    return agent != null && agent.alive;
  }

  /** Every run launched here, oldest first. */
  List<String> launched() {
    return List.copyOf(launched);
  }

  /** The runs whose agent is still running, oldest first. */
  List<String> live() {
    return launched.stream().filter(this::alive).toList();
  }

  String file(String path) {
    return files.get(path);
  }

  List<List<String>> commands() {
    return List.copyOf(commands);
  }

  /** The commands, each joined on spaces, that contain {@code fragment}. */
  List<String> commandsContaining(String fragment) {
    return commands.stream()
        .map(command -> String.join(" ", command))
        .filter(joined -> joined.contains(fragment))
        .toList();
  }

  /** {@code repo} holds uncommitted work, as {@code git status --porcelain} reports it. */
  void dirty(String repo, String porcelain) {
    dirty.put(repo, porcelain);
  }

  void checkedOut(String branch) {
    this.branch = branch;
  }

  /** Every git command fails with {@code message}. */
  void gitFails(String message) {
    gitFails(message, null);
  }

  /** The git subcommand {@code verb} fails with {@code message}; every one when it is null. */
  void gitFails(String message, String verb) {
    this.gitFailure = message;
    this.gitFailingVerb = verb;
  }

  /** Runs {@code hook} before every git command, as something that happens while a rescue runs. */
  void beforeGit(Runnable hook) {
    this.beforeGit = hook;
  }

  /** The container is stopped: incus lists it so, and nothing inside it answers. */
  void stopped() {
    this.running = false;
  }

  /** Whether commands into the container fail while incus still lists it running. */
  void unreachable(boolean unreachable) {
    this.unreachable = unreachable;
  }

  /** Whether a kill leaves the agent running, as a unit that ignores its signals would. */
  void survivesKill(boolean survives) {
    this.survivesKill = survives;
  }

  /**
   * Runs {@code hook} once, right after the next probe of whether an agent's process is alive has
   * been answered: what happens between a status read and whatever acts on it.
   */
  void afterAliveProbe(Runnable hook) {
    afterAliveProbe.set(hook);
  }

  /** Whether no signal reaches a unit: the kill command itself fails, and nothing is signalled. */
  void undeliverable(boolean undeliverable) {
    this.undeliverable = undeliverable;
  }

  /** Runs {@code hook} once, right after the next SIGTERM has been delivered to a unit. */
  void afterSigterm(Runnable hook) {
    afterSigterm.set(hook);
  }

  /** Whether the dev user's systemd manager is gone: every question about a unit fails. */
  void managerDown(boolean down) {
    this.managerDown = down;
  }

  /** Whether the container refuses to kill an agent's unit: the signal fails, and says so. */
  void refusesKill(boolean refuses) {
    this.refusesKill = refuses;
  }

  /** Runs {@code hook} before every command, on the host or inside, that names {@code fragment}. */
  void before(String fragment, Runnable hook) {
    this.hookedFragment = fragment;
    this.hooked = hook;
  }

  List<String> commits() {
    return List.copyOf(commits);
  }

  @Override
  public Result exec(List<String> command) {
    commands.add(List.copyOf(command));
    if (!hookedFragment.isEmpty() && String.join(" ", command).contains(hookedFragment)) {
      hooked.run();
    }
    var boundary = command.indexOf("--");
    if (command.size() > 2 && "incus".equals(command.get(0)) && "list".equals(command.get(1))) {
      var asked = command.get(2);
      var name =
          asked.startsWith("^") && asked.endsWith("$")
              ? asked.substring(1, asked.length() - 1)
              : project;
      if (!instances.contains(name)) {
        return ok("[]");
      }
      var workspace = name.startsWith(project + "-") ? name.substring(project.length() + 1) : "";
      var keys =
          workspace.isEmpty()
              ? ""
              : (", \"config\": {\"user.sail.project\": \"%s\", \"user.sail.workspace\": \"%s\","
                      + " \"user.sail.spec\": \"%s\", \"user.sail.ready\": \"1\"}")
                  .formatted(project, workspace, workspace);
      return ok(
          "[{\"name\": \"%s\", \"status\": \"%s\", \"state\": {}%s}]"
              .formatted(name, running ? "Running" : "Stopped", keys));
    }
    if (!"incus".equals(command.get(0)) || !"exec".equals(command.get(1)) || boundary < 0) {
      return host(command);
    }
    if (!instances.contains(command.get(2))) {
      return fail("Error: Instance not found");
    }
    if (!running || unreachable) {
      return fail("Error: Instance is not running");
    }
    var inner = command.subList(boundary + 1, command.size());
    return switch (inner.get(0)) {
      case "cat" -> cat(inner.get(1));
      case "tail" -> tail(inner.getLast());
      case "kill" -> kill(inner);
      case "bash" -> bash(inner);
      case "systemctl" -> managerDown ? fail("Failed to connect to bus") : systemctl(inner);
      case "git" -> git(inner);
      case "rm" -> {
        remove(inner.getLast());
        yield ok("");
      }
      case "sh" -> sh(inner);
      case "flock" -> sh(inner.subList(2, inner.size()));
      default -> ok("");
    };
  }

  @Override
  public Result exec(List<String> command, Path workDir, Duration timeout) {
    return exec(command);
  }

  @Override
  public boolean isDryRun() {
    return false;
  }

  /**
   * Host-side commands: a watcher launched as a unit runs until its watch ends, and is found by its
   * process and by its unit while it does.
   */
  private Result host(List<String> command) {
    return switch (command.get(0)) {
      case "pgrep" ->
          command.getLast().startsWith("agent watch ")
                  && watched(command.getLast().substring(command.getLast().indexOf("--run ") + 6))
              ? ok("")
              : fail("");
      case "systemctl" ->
          !command.contains("is-active")
                  || watched(command.getLast().replace(WATCH_UNIT_PREFIX, ""))
              ? ok("")
              : fail("");
      case "systemd-run" -> {
        watchers.add(command.get(command.indexOf("--run") + 1));
        yield ok("");
      }
      case "incus" ->
          command.subList(1, 3).equals(List.of("file", "push")) ? pushed(command) : ok("");
      default -> ok("");
    };
  }

  /** A file pushed from the host lands at its path, holding the source's text under its mode. */
  private Result pushed(List<String> command) {
    if (!running || unreachable) {
      return fail("Error: Instance is not running");
    }
    var target = command.getLast();
    var path = target.substring(target.indexOf('/'));
    try {
      files.put(path, Files.readString(Path.of(command.get(command.size() - 2))));
    } catch (IOException e) {
      return fail(e.getMessage());
    }
    var mode = command.indexOf("--mode");
    if (mode >= 0) {
      modes.put(path, command.get(mode + 1));
    }
    return ok("");
  }

  /**
   * A folder put in place of another in one step: the old one's files go, the new one's move. The
   * listing of the folders sail stamped answers from the files held under the skills directory.
   */
  private Result sh(List<String> inner) {
    if (!failingFragment.isEmpty() && String.join(" ", inner).contains(failingFragment)) {
      return fail(failingWith);
    }
    if (ReportLines.asks(inner)) {
      return ReportLines.answer(files.get(inner.get(4)), inner);
    }
    if (inner.get(2).startsWith("ticks() {")) {
      return haltStarted(inner.get(4), inner.get(5));
    }
    if (inner.get(2).startsWith("cat -- \"$1\" 2>/dev/null || [ ! -e")) {
      return ok(Objects.requireNonNullElse(files.get(inner.get(4)), ""));
    }
    if (inner.get(2).startsWith("for d in")) {
      var skillsDir = inner.getLast();
      var stamped =
          files.keySet().stream()
              .filter(path -> path.startsWith(skillsDir + "/") && path.endsWith("/.sail-skill"))
              .map(path -> path.substring(skillsDir.length() + 1, path.lastIndexOf('/')))
              .filter(name -> !name.contains("/"))
              .sorted()
              .toList();
      return ok(stamped.isEmpty() ? "" : String.join("\n", stamped) + "\n");
    }
    if (!inner.get(2).contains("mv -T \"$2\" \"$1\"")) {
      return ok("");
    }
    var folder = inner.get(4);
    var build = inner.get(5);
    remove(folder);
    for (var path : filesUnder(build)) {
      var placed = folder + path.substring(build.length());
      files.put(placed, files.remove(path));
      Optional.ofNullable(modes.remove(path)).ifPresent(mode -> modes.put(placed, mode));
    }
    return ok("");
  }

  private void remove(String path) {
    files.remove(path);
    modes.remove(path);
    filesUnder(path)
        .forEach(
            under -> {
              files.remove(under);
              modes.remove(under);
            });
  }

  private Result cat(String path) {
    if (path.equals(ContainerSailSetup.STAMP_PATH)) {
      return ok(ContainerSailSetup.fingerprint());
    }
    if (path.startsWith("/proc/")) {
      var pid = path.split("/")[2];
      var named = holder(pid);
      if (named == null) {
        return ok(pid + " (bash) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 4242 0 0");
      }
      return named.alive ? ok(named.stat()) : fail("cat: " + path + ": No such file or directory");
    }
    var content = files.get(path);
    return content == null ? fail("cat: " + path + ": No such file or directory") : ok(content);
  }

  /** The file's last bytes, as {@code tail} answers, saying what it says of a missing file. */
  private Result tail(String path) {
    var content = files.get(path);
    return content == null
        ? fail("tail: cannot open '" + path + "' for reading: No such file or directory")
        : ok(content);
  }

  /** The process {@code pid} names: the live one holding it, else one that did, else none. */
  private Agent holder(String pid) {
    var named =
        agents.values().stream().filter(agent -> String.valueOf(agent.pid).equals(pid)).toList();
    return named.stream()
        .filter(agent -> agent.alive)
        .findFirst()
        .orElse(named.stream().findFirst().orElse(null));
  }

  private Result kill(List<String> inner) {
    var agent = holder(inner.getLast());
    if (inner.contains("-0")) {
      var answer = agent != null && agent.alive ? ok("") : fail("no such process");
      Optional.ofNullable(afterAliveProbe.getAndSet(null)).ifPresent(Runnable::run);
      return answer;
    }
    end(agent);
    return ok("");
  }

  private Result bash(List<String> inner) {
    if (!failingFragment.isEmpty() && String.join(" ", inner).contains(failingFragment)) {
      return fail(failingWith);
    }
    if (inner.get(2).contains("base64 -w0")) {
      return ok(
          inner.subList(6, inner.size()).stream()
              .map(path -> files.getOrDefault(path, "") + "\n")
              .collect(Collectors.joining()));
    }
    if (ScriptedShellExecutor.reachableContainer(String.join(" ", inner)).isPresent()) {
      return presence(inner.get(inner.size() - 2), inner.getLast());
    }
    var script = inner.stream().filter(arg -> arg.contains("printf '%s' \"$1\" >")).findFirst();
    if (script.isPresent()) {
      files.put(inner.get(inner.size() - 1), inner.get(inner.size() - 2));
    }
    return ok("");
  }

  /**
   * The halt of a process a wrapper started: the process its pid file names is signalled only while
   * it has the start its record holds, and the script says {@code alive}, or {@code gone} with the
   * pid file removed.
   */
  private Result haltStarted(String pidPath, String startPath) {
    var agent = Optional.ofNullable(files.get(pidPath)).map(String::strip).map(this::holder);
    var mine = Optional.ofNullable(files.get(startPath));
    var ours = agent.filter(found -> found.alive && mine.filter(found.stat()::equals).isPresent());
    ours.ifPresent(this::end);
    if (ours.filter(found -> found.alive).isPresent()) {
      return ok("alive");
    }
    remove(pidPath);
    return ok("gone");
  }

  /**
   * The answer to "is this run's agent there": the process its pid file names, or else the one its
   * unit's manager names — which a manager that is down cannot — is alive or gone.
   */
  private Result presence(String pidPath, String service) {
    var named = files.get(pidPath);
    if (named == null && !service.isEmpty() && managerDown) {
      return fail("Failed to connect to bus");
    }
    var agent =
        named != null
            ? Optional.ofNullable(holder(named.strip()))
            : Optional.ofNullable(
                agents.get(
                    service.replace(AgentUnit.RUN_UNIT_PREFIX, "").replace(SERVICE_SUFFIX, "")));
    return ok(agent.filter(found -> found.alive).isPresent() ? "alive" : "gone");
  }

  private Result systemctl(List<String> inner) {
    var service = inner.stream().filter(arg -> arg.endsWith(SERVICE_SUFFIX)).findFirst().orElse("");
    var agent =
        agents.get(service.replace(AgentUnit.RUN_UNIT_PREFIX, "").replace(SERVICE_SUFFIX, ""));
    var alive = agent != null && agent.alive;
    if (inner.contains("is-active")) {
      return alive ? ok("") : fail("");
    }
    if (inner.contains("kill")) {
      if (undeliverable) {
        return fail("Failed to kill unit: transport endpoint is not connected");
      }
      end(agent);
      if (inner.contains("--signal=SIGTERM")) {
        Optional.ofNullable(afterSigterm.getAndSet(null)).ifPresent(Runnable::run);
      }
      return refusesKill && inner.contains("--signal=SIGKILL")
          ? fail("Failed to kill unit: permission denied")
          : ok("");
    }
    if (inner.contains("--property=MainPID")) {
      return ok(alive ? String.valueOf(agent.pid) : "0");
    }
    if (inner.contains("show")) {
      return ok(
          "ActiveState=%s\nExecMainStatus=%d\nEnvironment=\n"
              .formatted(alive ? "active" : "inactive", agent == null ? 0 : agent.exitCode));
    }
    return ok("");
  }

  private void end(Agent agent) {
    if (agent != null && !survivesKill && !refusesKill) {
      agent.alive = false;
    }
  }

  private Result git(List<String> inner) {
    beforeGit.run();
    if (gitFailure != null && (gitFailingVerb == null || gitFailingVerb.equals(inner.get(3)))) {
      return fail(gitFailure);
    }
    var repo = inner.get(2).substring(inner.get(2).lastIndexOf('/') + 1);
    return switch (inner.get(3)) {
      case "rev-parse" -> ok(branch + "\n");
      case "status" -> ok(dirty.getOrDefault(repo, ""));
      case "commit" -> {
        commits.add(repo + ": " + inner.get(inner.size() - 1));
        dirty.remove(repo);
        yield ok("");
      }
      default -> ok("");
    };
  }

  private static Result ok(String stdout) {
    return new Result(0, stdout, "");
  }

  private static Result fail(String stderr) {
    return new Result(1, "", stderr);
  }
}
