/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.fail;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BoxCredentialFile;
import ai.singlr.sail.engine.Child;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.SpecCliHelper;
import ai.singlr.sail.engine.SshIdentityProvisioner;
import ai.singlr.sail.store.FeedFloors;
import ai.singlr.sail.sync.SyncedEntities;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import java.util.stream.Collectors;

/**
 * A fleet of boxes running sail's native binaries. Each box is a Podman container, the pod shares
 * one loopback, and main sits behind a real sshd whose {@code authorized_keys} forces {@code sail
 * _gateway} — the production sync lane end to end, on the artifact engineers install. A box is a
 * container rather than a directory because the native binary resolves its home through the passwd
 * entry, never {@code $HOME}.
 *
 * <p>Two binaries take part: {@link #candidate()} is the build under test and {@link #released()}
 * the release the fleet upgrades from. They arrive as {@code -Dsail.it.nativeBinary} and {@code
 * -Dsail.it.releasedBinary}; without them the tests skip, except under {@code
 * -Dsail.it.requireNative=true}, where a missing binary or an unreachable Podman fails loudly.
 *
 * <p>A box's server runs only for the duration of {@link Box#serving}, and a node's only while
 * main's sshd is down ({@link #offline}): a node server syncs on its own schedule, and a round the
 * test did not ask for would race the rounds it asserts on.
 */
public final class NativeFleet implements AutoCloseable {

  private static final String IMAGE = "sail-native-fleet";

  /**
   * The project the fleet's specs and files go to unless a test names another. Main catalogs it
   * when it is set up, unless it already holds it: the release the fleet upgrades from seeded a
   * project of this name by itself.
   */
  static final String PROJECT = "demo";

  private static final String PROVISION_MAIN =
      "set -e\n"
          + accountSteps()
          + """
      install -d -m 2770 -o root -g sail /var/lib/sail
      echo 'storage_backend: dir' > /var/lib/sail/host.yaml
      chgrp sail /var/lib/sail/host.yaml
      chmod 640 /var/lib/sail/host.yaml
      ssh-keygen -A >/dev/null
      """;
  private static final String REBUILD_MAIN =
      """
      set -e
      rm -rf /var/lib/sail/* /etc/ssh/ssh_host_*
      install -m 600 -o sail -g sail /dev/null /home/sail/.ssh/authorized_keys
      echo 'storage_backend: dir' > /var/lib/sail/host.yaml
      chgrp sail /var/lib/sail/host.yaml
      chmod 640 /var/lib/sail/host.yaml
      ssh-keygen -A >/dev/null
      """;
  private static final String SHARE_DATABASE_WITH_GATEWAY =
      "cd /var/lib/sail && chgrp sail sail.db* && chmod 660 sail.db*";
  private static final String PROVISION_NODE =
      """
      set -e
      install -d -m 700 /root/.sail /root/.ssh
      echo 'storage_backend: dir' > /root/.sail/host.yaml
      """;
  private static final Map<String, String> REPLICATED =
      replicated(
          "specs", "SELECT id, project, title, status, assignee FROM specs ORDER BY id",
          "spec_content", "SELECT spec_id, body, plan FROM spec_content ORDER BY spec_id",
          "projects", "SELECT name FROM projects ORDER BY name",
          "rooms", "SELECT id FROM rooms ORDER BY id",
          "fdes", "SELECT handle, role FROM fdes ORDER BY handle");
  private static final Duration COMMAND_DEADLINE = Duration.ofMinutes(3);

  private static final String KEEPS_IDLE =
      """
      bash <<'BASH'
      field() {
        while IFS= read -r -t 10 -u "$1" line && [ -n "${line%%$'\\r'}" ]; do
          case "${line,,}" in "$2":*) printf %%s "${line#*:}" | tr -d ' \\r' ;; esac
        done
      }
      exec 3<>/dev/tcp/127.0.0.1/%d
      printf 'GET /v1/health HTTP/1.1\\r\\nHost: box\\r\\n\\r\\n' >&3
      length=$(field 3 content-length)
      read -r -t 10 -u 3 -N "${length:-0}" body
      exec 4<>/dev/tcp/127.0.0.1/%d
      printf 'GET /v1/health HTTP/1.0\\r\\nConnection: keep-alive\\r\\n\\r\\n' >&4
      said=$(field 4 keep-alive)
      exec 4<&-
      read -r -t 45 -u 3 more
      case $? in
        0) echo "${said:-none} answered unasked" ;;
        1) echo "${said:-none} closed" ;;
        *) echo "${said:-none} open" ;;
      esac
      BASH
      """;

  private static final int FIRST_PORT = 7171;

  private static boolean imageReady;

  private final String pod;
  private final Path candidate;
  private final Path released;
  private final List<Box> boxes = new ArrayList<>();
  private Box main;
  private Daemon sshd;

  /**
   * The {@code sail} account's steps as {@code sail host ssh-identity} runs them on every box, one
   * shell line each, so the account the fleet logs in to is the one the product makes.
   */
  private static String accountSteps() {
    return SshIdentityProvisioner.account().stream()
        .map(step -> ((SshIdentityProvisioner.Run) step).command())
        .map(command -> command.stream().map(NativeFleet::quoted).collect(Collectors.joining(" ")))
        .collect(Collectors.joining("\n", "", "\n"));
  }

  private static String quoted(String argument) {
    return argument.matches("[A-Za-z0-9_./=:-]+")
        ? argument
        : "'" + argument.replace("'", "'\\''") + "'";
  }

  private NativeFleet(String pod, Path candidate, Path released) {
    this.pod = pod;
    this.candidate = candidate;
    this.released = released;
  }

  public record Result(int exit, String output) {}

  @FunctionalInterface
  public interface Work {
    void run() throws Exception;
  }

  public static NativeFleet openOrSkip() throws Exception {
    var binaries = NativeBinaries.requireOrSkip("the native fleet");
    NativeBinaries.requireOrSkip("the native fleet", podmanUnavailable());
    requireImage();
    var pod = "sail-fleet-" + UUID.randomUUID().toString().substring(0, 8);
    ok(run(COMMAND_DEADLINE, List.of("podman", "pod", "create", "--share", "net", "--name", pod)));
    return new NativeFleet(pod, binaries.candidate(), binaries.released());
  }

  public Path candidate() {
    return candidate;
  }

  /** The release the fleet upgrades from, which {@code .github/released-tag} pins. */
  public Path released() {
    return released;
  }

  public Box main(String handle, Path binary) throws Exception {
    if (main != null) {
      throw new IllegalStateException("Fleet already has a main box");
    }
    var box = launch(handle, true, "/var/lib/sail/sail.db");
    box.shOk(PROVISION_MAIN);
    box.install(binary);
    setUpMain(box);
    main = box;
    sshd = box.sshd();
    return box;
  }

  private static void setUpMain(Box box) throws Exception {
    box.shOk(SHARE_DATABASE_WITH_GATEWAY);
    box.sailOk("host", "sync", "--as-main");
    box.sailOk("host", "config", "set", "sync-handle", box.name);
    box.sailOk("server", "init");
    box.sailOk("fde", "add", box.name, "--role", "admin", "--email", box.name + "@example.dev");
    if (box.query("SELECT count(*) FROM projects WHERE name = '" + PROJECT + "'")
        .strip()
        .equals("0")) {
      box.catalog(PROJECT);
    }
  }

  /**
   * Sets main up again at its address, as a VM deleted and set up with {@code sudo sail init
   * --as-main} comes back: a new host key, {@code host.yaml}, {@code authorized_keys} and database.
   * Given {@code copy}, the path in main's box of a copy of its database, that copy is then put in
   * place of the new database and migrated, which restores the sail user's keys from it: the
   * README's restore, but for stopping and starting sail-api, which no box here runs.
   */
  public String rebuildMain(String copy) throws Exception {
    sshd.close();
    try {
      main.shOk(REBUILD_MAIN);
      main.sailOk("migrate");
      setUpMain(main);
      return copy == null ? "" : restore(copy);
    } finally {
      sshd = main.sshd();
    }
  }

  /**
   * Puts {@code copy}, the path in main's box of a copy of its database, in place of main's
   * database and migrates it, as the README's restore does but for stopping and starting sail-api,
   * which no box here runs. Returns what the migrate printed.
   */
  public String restoreMain(String copy) throws Exception {
    sshd.close();
    try {
      return restore(copy);
    } finally {
      sshd = main.sshd();
    }
  }

  private String restore(String copy) throws Exception {
    main.shOk(
        "install -m 660 -g sail "
            + copy
            + " /var/lib/sail/sail.db && rm -f /var/lib/sail/sail.db-wal"
            + " /var/lib/sail/sail.db-shm");
    return main.sailOk("migrate");
  }

  public Box node(String handle, Path binary) throws Exception {
    return node(handle, binary, new String[0]);
  }

  /** A node whose FDE main adds with {@code fdeFlags} besides its role, email and key. */
  public Box node(String handle, Path binary, String... fdeFlags) throws Exception {
    if (main == null) {
      throw new IllegalStateException("A node joins a main: create main first");
    }
    var box = launch(handle, false, "/root/.sail/sail.db");
    box.shOk(PROVISION_NODE);
    box.install(binary);
    box.sailOk("server", "init");
    if (!binary.equals(candidate)) {
      box.shOk("ssh-keyscan -H localhost > /root/.ssh/known_hosts 2>/dev/null");
    }
    var joined =
        json(
            box.sailOk(
                "join",
                "localhost",
                "--handle",
                handle,
                "--name",
                handle,
                "--email",
                handle + "@example.dev",
                "--json"));
    var add =
        new ArrayList<>(
            List.of(
                "fde",
                "add",
                handle,
                "--role",
                "member",
                "--email",
                handle + "@example.dev",
                "--key",
                (String) joined.get("public_key")));
    if (candidate.equals(main.binary) && joined.get("main_host_key") instanceof String pinned) {
      add.addAll(List.of("--main-host-key", pinned));
    }
    add.addAll(List.of(fdeFlags));
    main.sailOk(add.toArray(String[]::new));
    return box;
  }

  /** Gives main a new SSH host key and restarts its sshd, as a rebuilt main would come back. */
  public void rekeyMain() throws Exception {
    sshd.close();
    try {
      main.shOk("rm -f /etc/ssh/ssh_host_* && ssh-keygen -A >/dev/null");
    } finally {
      sshd = main.sshd();
    }
  }

  /** Runs {@code work} against {@code node}'s server while main is unreachable. */
  public void offline(Box node, Work work) throws Exception {
    sshd.close();
    try {
      node.serving(work);
    } finally {
      sshd = main.sshd();
    }
  }

  public void assertConverged(Box... nodes) throws Exception {
    var expected = main.replicated();
    for (var node : nodes) {
      assertEquals(expected, node.replicated(), () -> node.name + " has not converged with main");
    }
  }

  /**
   * Asserts that {@code node}, scoped to {@code projects}, holds exactly main's rows and change-log
   * heads of those projects, and no row, head or history of any other.
   */
  public void assertScopedTo(Box node, String... projects) throws Exception {
    var in = "('" + String.join("', '", projects) + "')";
    for (var table : SCOPED.entrySet()) {
      assertEquals(
          main.query(table.getValue().formatted("WHERE " + scopedBy(table.getKey()) + " IN " + in)),
          node.query(table.getValue().formatted("")),
          () -> node.name + "'s " + table.getKey() + " are not main's within " + in);
    }
    assertEquals(
        main.query(HEADS.formatted("AND h.project IN " + in)),
        node.query(HEADS.formatted("")),
        () -> node.name + "'s change-log heads are not main's within " + in);
    assertEquals(
        "0",
        node.query(
                "SELECT count(*) FROM change_log l WHERE NOT EXISTS (SELECT 1 FROM change_heads h"
                    + " WHERE h.entity_type = l.entity_type AND h.entity_id = l.entity_id)")
            .strip(),
        () -> node.name + " keeps history of an entity it holds no head of");
  }

  private static String scopedBy(String table) {
    return "projects".equals(table) ? "name" : "project";
  }

  private static final Map<String, String> SCOPED =
      replicated(
          "specs", "SELECT id, project, title, status, assignee FROM specs %s ORDER BY id",
          "projects", "SELECT name FROM projects %s ORDER BY name",
          "rooms", "SELECT id FROM rooms %s ORDER BY id",
          "runs", "SELECT id, status FROM runs %s ORDER BY id",
          "project_files",
              "SELECT project, path, content_hash, mode FROM project_files %s ORDER BY id");

  /**
   * Asserts that every node's change-log heads — each entity's id, rev, kind and author, for every
   * synced type — equal main's: after a fleet's final round, no box holds a revision main never
   * minted or records another author for one.
   */
  public void assertHeadsAgree(Box... nodes) throws Exception {
    var expected = main.query(HEADS.formatted(""));
    for (var node : nodes) {
      assertEquals(
          expected,
          node.query(HEADS.formatted("")),
          () -> node.name + "'s change-log heads differ from main's");
    }
  }

  /**
   * The heads of every synced type: a box's own bookkeeping in the log, the change feed's floor
   * ({@link FeedFloors#TYPE}), is no entity's and is never synced, so it is no box's to agree on.
   */
  private static final String HEADS =
      """
      SELECT l.entity_type, l.entity_id, l.rev, l.kind, l.actor
      FROM change_heads h JOIN change_log l ON l.seq = h.seq
      WHERE l.entity_type IN (%s) %%s
      ORDER BY l.entity_type, l.entity_id"""
          .formatted(
              SyncedEntities.all().stream()
                  .map(entity -> "'" + entity.type() + "'")
                  .collect(Collectors.joining(", ")));

  public static Map<String, Object> json(String output) {
    return YamlUtil.parseMap(lastLineStarting("{", output));
  }

  public static List<Map<String, Object>> jsonList(String output) {
    return YamlUtil.parseList(lastLineStarting("[", output));
  }

  private static String lastLineStarting(String opening, String output) {
    return output
        .lines()
        .filter(line -> line.startsWith(opening))
        .reduce((first, second) -> second)
        .orElseGet(() -> fail("no JSON line opening with " + opening + " in:\n" + output));
  }

  /**
   * Removes the fleet's pod, then ends main's sshd and reads its output to the end: its pipe is
   * closed before this returns, never left to the JDK's reaper or its reader a moment after. A
   * failure to remove the pod is the one thrown; one ending sshd is added to it as suppressed.
   */
  @Override
  public void close() throws Exception {
    try (AutoCloseable ending = this::endSshd) {
      run(COMMAND_DEADLINE, List.of("podman", "pod", "rm", "-f", "-t", "0", pod));
    }
  }

  /** Ends main's sshd; interrupted meanwhile, it says so and keeps the thread interrupted. */
  private void endSshd() throws InterruptedException {
    if (sshd == null) {
      return;
    }
    try {
      sshd.end();
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw interrupted;
    }
  }

  private Box launch(String name, boolean isMain, String db) throws Exception {
    var container = pod + "-" + name;
    ok(
        run(
            COMMAND_DEADLINE,
            List.of(
                "podman",
                "run",
                "-d",
                "--pod",
                pod,
                "--name",
                container,
                "--hostname",
                name + "-box",
                "-e",
                "SAIL_NO_UPDATE_CHECK=1",
                IMAGE,
                "sleep",
                "infinity")));
    var box = new Box(name, container, FIRST_PORT + boxes.size(), isMain, db);
    boxes.add(box);
    return box;
  }

  private static String podmanUnavailable() throws Exception {
    try {
      var version = run(COMMAND_DEADLINE, List.of("podman", "version"));
      return version.exit() == 0 ? null : "podman version failed: " + version.output();
    } catch (IOException e) {
      return "podman is not installed: " + e.getMessage();
    }
  }

  /**
   * The fleet's image, which {@code ci/images fleet-image bake} builds before any test (the CI lane
   * restores it from a cache or bakes it on a miss): the build is the only step that reaches an
   * external host for packages, and no test builds it, so a missing image fails every test at once,
   * naming the bake, instead of each retrying a build until the job's own limit.
   */
  private static synchronized void requireImage() throws Exception {
    if (imageReady) {
      return;
    }
    assertEquals(
        0,
        run(COMMAND_DEADLINE, List.of("podman", "image", "exists", IMAGE)).exit(),
        "the fleet's image "
            + IMAGE
            + " is not on this machine: bake it with ci/images fleet-image bake");
    imageReady = true;
  }

  private static Map<String, String> replicated(String... tableThenQuery) {
    var queries = new LinkedHashMap<String, String>();
    for (var i = 0; i < tableThenQuery.length; i += 2) {
      queries.put(tableThenQuery[i], tableThenQuery[i + 1]);
    }
    return queries;
  }

  private static String ok(Result result) {
    assertEquals(0, result.exit(), result::output);
    return result.output();
  }

  private static Result run(Duration deadline, List<String> command) throws Exception {
    var ran = Child.run(new ProcessBuilder(command).redirectErrorStream(true), "", deadline);
    return new Result(ran.exit(), ran.stdout());
  }

  public final class Box {

    private final String name;
    private final String container;
    private final int port;
    private final boolean isMain;
    private final String db;
    private Path binary;

    private Box(String name, String container, int port, boolean isMain, String db) {
      this.name = name;
      this.container = container;
      this.port = port;
      this.isMain = isMain;
      this.db = db;
    }

    /**
     * Puts {@code binary} on the box's path and migrates, exactly what {@code sail upgrade} does.
     */
    public void install(Path binary) throws Exception {
      ok(
          run(
              COMMAND_DEADLINE,
              List.of("podman", "cp", binary.toString(), container + ":/usr/local/bin/sail")));
      shOk("chmod 755 /usr/local/bin/sail");
      this.binary = binary;
      sailOk("migrate");
    }

    /**
     * Upgrades the box to {@code binary} with the installed sail's own {@code upgrade --binary}, as
     * an operator upgrades a box, and returns what it printed.
     */
    public String upgrade(Path binary) throws Exception {
      ok(
          run(
              COMMAND_DEADLINE,
              List.of("podman", "cp", binary.toString(), container + ":/tmp/sail-upgrade")));
      var printed = sailOk("upgrade", "--binary", "/tmp/sail-upgrade");
      this.binary = binary;
      return printed;
    }

    public String version() throws Exception {
      return sailOk("-V").strip().replaceFirst("^sail ", "");
    }

    public Result sail(String... args) throws Exception {
      var command = new ArrayList<>(exec());
      command.add("sail");
      command.addAll(List.of(args));
      return run(COMMAND_DEADLINE, command);
    }

    public String sailOk(String... args) throws Exception {
      var result = sail(args);
      assertEquals(
          0,
          result.exit(),
          () -> name + ": sail " + String.join(" ", args) + "\n" + result.output());
      return result.output();
    }

    public Result sh(String script) throws Exception {
      var command = new ArrayList<>(exec());
      command.addAll(List.of("sh", "-c", script));
      return run(COMMAND_DEADLINE, command);
    }

    public String shOk(String script) throws Exception {
      var result = sh(script);
      assertEquals(0, result.exit(), () -> name + ": " + script + "\n" + result.output());
      return result.output();
    }

    /** Runs {@code work} while this box's control-plane server is up, then stops the server. */
    public void serving(Work work) throws Exception {
      try (var server =
          new Daemon(this, "sail", List.of("sail", "server", "start", "--port", "" + port))) {
        work.run();
      }
    }

    private Daemon sshd() throws Exception {
      return new Daemon(this, "sshd", List.of("/usr/sbin/sshd", "-D", "-e"));
    }

    /**
     * Creates {@code count} specs named {@code prefix-N}, each body a unicode heading over {@code
     * bodyBytes} of filler. Only callable inside {@link #serving}.
     */
    public void createSpecs(String prefix, int count, int bodyBytes) throws Exception {
      createSpecs(prefix, count, bodyBytes, PROJECT);
    }

    /** As {@link #createSpecs(String, int, int)}, in {@code project}. */
    public void createSpecs(String prefix, int count, int bodyBytes, String project)
        throws Exception {
      shOk(
          """
          seq 1 %d | xargs -P 8 -I{} sh -c '
            { echo "# %s {} ✓ 日本語"; yes "filler for %s {}" | head -c %d; } > /tmp/%s-{}.md
            sail spec create --server %s --id %s-{} --title "%s {} ✓" -p %s \\
              --body-file /tmp/%s-{}.md >/dev/null'
          """
              .formatted(
                  count, prefix, prefix, bodyBytes, prefix, server(), prefix, prefix, project,
                  prefix));
    }

    /** Catalogs {@code projects} on this box, as an engineer creates one never provisioned. */
    public void catalog(String... projects) throws Exception {
      for (var project : projects) {
        sailOk("project", "create", project, "--image", "ubuntu/24.04");
      }
    }

    /** Runs {@code sail} against this box's control-plane server; only inside {@link #serving}. */
    public String apiOk(String... args) throws Exception {
      return sailOk(throughApi(args));
    }

    /** Runs {@code sail args} against this box's API, as {@link #apiOk}, whatever it exits. */
    public Result api(String... args) throws Exception {
      return sail(throughApi(args));
    }

    private String[] throughApi(String... args) {
      var command = new ArrayList<>(List.of(args));
      command.addAll(List.of("--server", server()));
      return command.toArray(String[]::new);
    }

    /**
     * Runs the {@code spec} CLI a project container gets, as an engineer's shell or an IDE agent
     * runs it: with no run credential, so it presents the box credential next to this box's API
     * socket. Only inside {@link #serving}.
     */
    public Result interactiveSpec(String... args) throws Exception {
      var script = Files.createTempFile("spec", ".sh");
      try {
        Files.writeString(
            script,
            SpecCliHelper.scriptContent()
                .replace(SailPaths.apiSocketContainerPath().toString(), apiSocket()));
        ok(
            run(
                COMMAND_DEADLINE,
                List.of("podman", "cp", script.toString(), container + ":/usr/local/bin/spec")));
      } finally {
        Files.delete(script);
      }
      var command = new ArrayList<>(exec());
      command.addAll(List.of("bash", "/usr/local/bin/spec"));
      command.addAll(List.of(args));
      return run(COMMAND_DEADLINE, command);
    }

    /** The box credential this box's containers read, as its socket directory holds it now. */
    public String boxCredential() throws Exception {
      return shOk("cat " + boxCredentialPath()).strip();
    }

    /** Where this box keeps the box credential its containers read, on a node alone. */
    public Path boxCredentialPath() {
      return SailPaths.apiSocketHostDir(Path.of(db).getParent())
          .resolve(BoxCredentialFile.FILE_NAME);
    }

    /**
     * The HTTP status this box's API socket answers {@code GET /v1/whoami} with for {@code bearer}.
     */
    public String whoamiStatus(String bearer) throws Exception {
      return shOk("curl -s -o /dev/null -w '%{http_code}' --unix-socket "
              + apiSocket()
              + " -H 'Authorization: Bearer "
              + bearer
              + "' http://sail/v1/whoami")
          .strip();
    }

    /**
     * What this box's API does with a connection no request is using, as a client meets it over
     * TCP: the idle time its {@code Keep-Alive} answer to an HTTP/1.0 keep-alive request says, then
     * whether a connection it answered over HTTP/1.1 is still open 45 s on, past the JDK's own 30 s
     * and the 10 s its sweep waits between looks: the idle time it said, then {@code open}, {@code
     * closed}, or {@code answered unasked} when the server sent more on it; {@code none} for the
     * idle time when it said none. The wait is a read of that connection, which ends at once when
     * the server closes it. Only inside {@link #serving}.
     */
    public String keepsIdle() throws Exception {
      return shOk(KEEPS_IDLE.formatted(port, port)).strip();
    }

    private String apiSocket() {
      return SailPaths.apiSocketHostDir(Path.of(db).getParent()).resolve("api.sock").toString();
    }

    /** Runs {@code sql} on this box's database, fed on stdin so it may quote freely. */
    public void execute(String sql) throws Exception {
      shOk("sqlite3 " + db + " <<'SQL'\n" + sql + "\nSQL");
    }

    public void retitle(String spec, String title) throws Exception {
      sailOk("spec", "update", "--server", server(), spec, "--title", title);
    }

    public String title(String spec) throws Exception {
      return query("SELECT title FROM specs WHERE id = '" + spec + "'").strip();
    }

    public String query(String sql) throws Exception {
      return shOk("sqlite3 " + db + " \"" + sql + "\"");
    }

    Map<String, String> replicated() throws Exception {
      var digests = new LinkedHashMap<String, String>();
      for (var table : REPLICATED.entrySet()) {
        digests.put(
            table.getKey(),
            shOk("sqlite3 " + db + " \"" + table.getValue() + "\" | md5sum").strip());
      }
      digests.put("specs.count", query("SELECT count(*) FROM specs").strip());
      return digests;
    }

    private String server() {
      return "http://127.0.0.1:" + port;
    }

    private List<String> exec() {
      var command = new ArrayList<>(List.of("podman", "exec"));
      if (isMain) {
        command.addAll(List.of("-e", "SAIL_DATA_DIR=/var/lib/sail"));
      }
      command.addAll(List.of(container, "sh", "-c", "umask 0007; exec \"$@\"", "sh"));
      return command;
    }
  }

  /**
   * A foreground process in a box, owned by the test: up once it says it is listening, down once
   * the process has exited. Nothing daemonizes, because a box's init reaps no one and a process
   * that outlived its parent would never be seen to stop.
   */
  private static final class Daemon implements AutoCloseable {

    private final Box box;
    private final String processName;
    private final Process process;
    private final StringBuilder log = new StringBuilder();
    private final Thread drain;

    private Daemon(Box box, String processName, List<String> command) throws Exception {
      this.box = box;
      this.processName = processName;
      var exec = new ArrayList<>(box.exec());
      exec.addAll(command);
      process = new ProcessBuilder(exec).redirectErrorStream(true).start();
      process.getOutputStream().close();
      process.getErrorStream().close();
      var reader =
          new BufferedReader(
              new InputStreamReader(process.getInputStream(), StandardCharsets.UTF_8));
      try {
        awaitListening(reader);
      } catch (IOException | AssertionError notListening) {
        process.destroyForcibly();
        process.waitFor();
        reader.close();
        throw notListening;
      }
      drain = Thread.ofVirtual().start(() -> drain(reader));
    }

    @Override
    public void close() throws Exception {
      try {
        box.shOk("pkill -x " + processName);
        if (!process.waitFor(COMMAND_DEADLINE.toMillis(), TimeUnit.MILLISECONDS)) {
          fail(box.name + ": " + processName + " did not stop:\n" + log);
        }
      } finally {
        end();
      }
    }

    /** Ends the process however it stands and waits until what it said is read and closed. */
    private void end() throws InterruptedException {
      process.destroyForcibly();
      process.waitFor();
      drain.join();
    }

    /** Keeps what the daemon says until its output ends, then closes it. */
    private void drain(BufferedReader reader) {
      try (reader) {
        reader.lines().forEach(log::append);
      } catch (IOException | UncheckedIOException gone) {
        var unused = gone;
      }
    }

    private void awaitListening(BufferedReader reader) throws IOException {
      for (var line = reader.readLine(); line != null; line = reader.readLine()) {
        log.append(line).append('\n');
        if (line.contains("listening")) {
          return;
        }
      }
      fail(box.name + ": " + processName + " exited before listening:\n" + log);
    }
  }
}
