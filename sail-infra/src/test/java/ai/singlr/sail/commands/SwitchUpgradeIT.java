/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.AbstractIncusIT;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.store.SchemaManager;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

/**
 * The switch to channels as a running box takes it on upgrade (V8, rules 3 and 6 to 14): a box on
 * the release {@code .github/released-tag} pins (0.82.8, the upgrade floor, rule 29), holding
 * projects, people of every kind and workspaces of every kind, is upgraded with that release's own
 * {@code sail upgrade --binary} to the build under test. The database is copied before its schema
 * moves, and the copy named; then the server's switch makes each project a channel of everyone who
 * could see it, and each owned workspace its owner's private thread with Sail's one note and the
 * workspace its shared computer, a spec workspace's label taken off; and nothing is deleted. A
 * restart makes nothing twice. The box is an incus system container with no Incus of its own, so
 * the workspaces are what a stand-in {@code incus} on its path lists, as Incus lists them, keys and
 * all; it answers a list, a read of one instance and a write of its keys, and refuses the rest.
 */
@Timeout(value = 10, unit = TimeUnit.MINUTES)
class SwitchUpgradeIT extends AbstractIncusIT {

  private static final String BOX = "sail-it-switch-upgrade";
  private static final String INSTALLED = "/usr/local/bin/sail";
  private static final String STAGED = "/root/staged/sail";
  private static final String DB = "/var/lib/sail/sail.db";
  private static final String INSTANCES = "/var/lib/sail-it/instances.json";
  private static final String NOTE =
      "Your workspace %s from before channels. Its Terminal and Files are here.";
  private static final Duration COMMAND_DEADLINE = Duration.ofMinutes(5);

  private static final String PROVISION =
      """
      set -e
      install -d -m 700 /root/.sail
      printf 'storage_backend: dir\\n' > /root/.sail/host.yaml
      sail server init
      sail host sync --as-main
      sail host config set sync-handle uday
      sail host service install
      sail host ssh-identity
      sail fde add uday --role admin --email uday@example.dev
      sail fde add bob --role member --email bob@example.dev
      sail fde add cyd --role viewer --email cyd@example.dev
      sail fde add dee --role member --email dee@example.dev
      sail fde add eve --role member --email eve@example.dev
      sail fde add fay --role member --email fay@example.dev
      sail project create app --image ubuntu/24.04
      sail project create web --image ubuntu/24.04
      sail migrate
      """;

  /**
   * What the stand-in {@code incus} answers: {@code list} (all, or one by {@code ^name$}), {@code
   * query /1.0/instances/<name>}, and {@code config set <name> key=value…}, an empty value taking
   * the key off, as Incus does; anything else is refused, as an Incus that cannot do it.
   */
  private static final String INCUS =
      """
      #!/usr/bin/python3 -I
      import json, sys
      path = '%s'
      args = sys.argv[1:]
      with open(path) as f:
          data = json.load(f)
      if args[:1] == ['list']:
          named = [a for a in args[1:] if a.startswith('^')]
          if named:
              data = [i for i in data if i['name'] == named[0].strip('^$')]
          print(json.dumps(data))
          sys.exit(0)
      if args[:1] == ['query'] and len(args) > 1 and args[1].startswith('/1.0/instances/'):
          found = [i for i in data if i['name'] == args[1].rsplit('/', 1)[1]]
          if not found:
              sys.stderr.write('Error: Instance not found\\n')
              sys.exit(1)
          print(json.dumps(found[0]))
          sys.exit(0)
      if args[:2] == ['config', 'set'] and len(args) > 2:
          for instance in data:
              if instance['name'] == args[2]:
                  for assignment in args[3:]:
                      key, _, value = assignment.partition('=')
                      if value:
                          instance['config'][key] = value
                      else:
                          instance['config'].pop(key, None)
          with open(path, 'w') as f:
              json.dump(data, f)
          sys.exit(0)
      sys.stderr.write('incus here answers list, query and config set alone: ' + ' '.join(args) + '\\n')
      sys.exit(1)
      """
          .formatted(INSTANCES);

  @Test
  void aBoxOnTheFloorUpgradesIntoChannelsAndPrivateThreadsKeepingEverything() throws Exception {
    var binaries = NativeBinaries.requireOrSkip("the switch upgrade end to end");
    ensureIncusOrSkip();
    try {
      launchPrepared(BOX);
      UserUnitFixture.await(this::booted, "the box's systemd to finish booting");
      push(binaries.released(), INSTALLED);
      push(binaries.candidate(), STAGED);
      rootOk(PROVISION);
      assertEquals(
          Integer.toString(NativeBinaries.FLOOR_SCHEMA),
          query("SELECT max(version) FROM schema_version"),
          "the release an upgrade starts from made this database");
      seed();
      var before = held();

      var upgraded = root(INSTALLED + " upgrade --binary " + STAGED);
      System.out.println(upgraded.stdout() + upgraded.stderr());
      assertEquals(0, upgraded.exitCode(), () -> upgraded.stdout() + upgraded.stderr() + journal());

      theDatabaseWasCopiedFirstAndTheCopyNamed(upgraded.stdout() + upgraded.stderr(), before);
      awaitListening();
      everyProjectIsAChannelOfEveryoneWhoCouldSeeIt();
      everyOwnedWorkspaceIsItsOwnersPrivateThread();
      assertEquals(before, held(), "nothing the box held is deleted");

      rootOk("systemctl restart sail-api");
      awaitListening();
      assertEquals(2L, count("SELECT COUNT(*) FROM switched_workspaces"), "a restart makes none");
      assertEquals(2L, count("SELECT COUNT(*) FROM switched_projects"));
      assertEquals(before, held(), "nothing the box held is deleted");
    } finally {
      deleteContainerQuietly(BOX);
    }
  }

  /**
   * What the box holds before its upgrade: dee scoped to {@code app}, eve to nothing, fay disabled;
   * {@code app} made by bob and {@code web} by someone no longer here; bob's channel {@code app},
   * its Environment, with a thread already sharing his workspace {@code try}; and the workspaces:
   * bob's {@code try} running and his spec workspace {@code fix} stopped, an ownerless one, dee's
   * in {@code web} (which she could not see), and a thread's own computer.
   */
  private void seed() throws Exception {
    rootOk(
        "sqlite3 "
            + DB
            + " \"UPDATE fdes SET scope = 'granted' WHERE handle IN ('dee', 'eve');"
            + " INSERT INTO project_grants (fde_id, project, granted_at)"
            + " SELECT id, 'app', 1 FROM fdes WHERE handle = 'dee';"
            + " UPDATE fdes SET status = 'disabled' WHERE handle = 'fay';"
            + " UPDATE projects SET created_by = 'bob' WHERE name = 'app';"
            + " UPDATE projects SET created_by = 'gone' WHERE name = 'web';"
            + " INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " SELECT 'ch-app', 'app', id, 'c1', 1 FROM fdes WHERE handle = 'bob';"
            + " INSERT INTO channel_members (channel_id, member_id, kind, name, joined_at)"
            + " SELECT 'ch-app', id, 'person', 'Bob', 1 FROM fdes WHERE handle = 'bob';"
            + " INSERT INTO channel_environments (channel_id, project) VALUES ('ch-app', 'app');"
            + " INSERT INTO threads (id, channel_id, title, visibility, owner_id, last_seq,"
            + " last_author_id, last_text, last_at, activity, created_at)"
            + " SELECT 'th-older', 'ch-app', 'Older', 'channel', id, 1, id, 'Hi.', 1, 1, 1"
            + " FROM fdes WHERE handle = 'bob';"
            + " INSERT INTO thread_participants (thread_id, member_id, since)"
            + " SELECT 'th-older', id, 1 FROM fdes WHERE handle = 'bob';"
            + " INSERT INTO messages (thread_id, seq, author_id, kind, text, at, event)"
            + " SELECT 'th-older', 1, id, 'text', 'Hi.', 1, 1 FROM fdes WHERE handle = 'bob';"
            + " INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " VALUES ('th-older', 'app', 'try', 'running', 1, 1);\"");
    var bob = query("SELECT id FROM fdes WHERE handle = 'bob'");
    var dee = query("SELECT id FROM fdes WHERE handle = 'dee'");
    var instances =
        String.join(
            ", ",
            workspace("app", "try", "Running", owned("bob", bob)),
            workspace(
                "app",
                "fix",
                "Stopped",
                owned("bob", bob) + ", \\\"user.sail.spec\\\": \\\"fix-login\\\""),
            workspace("app", "old", "Stopped", ""),
            workspace("web", "side", "Running", owned("dee", dee)),
            workspace("app", "late", "Running", owned("bob", bob), "2999-01-01T00:00:00Z"),
            workspace(
                "app",
                "t-1234abcd",
                "Running",
                owned("bob", bob) + ", \\\"user.sail.thread\\\": \\\"th-other\\\""));
    rootOk(
        "install -d -m 700 /var/lib/sail-it && printf '%s' \"["
            + instances
            + "]\" > "
            + INSTANCES
            + " && cat > /usr/local/bin/incus <<'SHIM'\n"
            + INCUS
            + "SHIM\nchmod 755 /usr/local/bin/incus");
  }

  private void theDatabaseWasCopiedFirstAndTheCopyNamed(String said, String before)
      throws Exception {
    var copies =
        rootOk("ls /var/lib/sail/sail-schema-" + NativeBinaries.FLOOR_SCHEMA + "-*.db").strip();
    assertEquals(1, copies.lines().count(), copies);
    assertTrue(
        said.contains("Copied the database to " + copies + " before moving its schema"), said);
    assertEquals(
        Integer.toString(NativeBinaries.FLOOR_SCHEMA),
        ok(List.of("sqlite3", copies, "SELECT max(version) FROM schema_version")).strip());
    assertEquals("600", rootOk("stat -c %a " + copies).strip(), "the copy is its owner's alone");
    assertEquals(
        before.lines().filter(line -> line.startsWith("fdes|")).toList(),
        ok(List.of("sqlite3", copies, "SELECT 'fdes|' || COUNT(*) FROM fdes")).lines().toList());
    assertEquals(
        Integer.toString(SchemaManager.CURRENT_VERSION),
        query("SELECT max(version) FROM schema_version"));
  }

  /**
   * {@code app} keeps bob's channel and {@code web} is made one by the first admin; each is joined
   * by every active person who could see it: uday the admin, bob of every project, cyd the viewer,
   * and dee in {@code app} alone; never eve, granted nothing, nor fay, disabled.
   */
  private void everyProjectIsAChannelOfEveryoneWhoCouldSeeIt() throws Exception {
    assertEquals(
        "app|ch-app\nweb|web",
        query(
            "SELECT e.project || '|' || CASE WHEN c.id = 'ch-app' THEN c.id ELSE c.name END"
                + " FROM channel_environments e JOIN channels c ON c.id = e.channel_id"
                + " ORDER BY e.project"));
    assertEquals("bob,cyd,dee,uday", membersOf("app"));
    assertEquals("bob,cyd,uday", membersOf("web"));
    assertEquals(
        "uday",
        query(
            "SELECT f.handle FROM channels c JOIN fdes f ON f.id = c.created_by"
                + " WHERE c.name = 'web'"));
  }

  /**
   * Bob's {@code try}, and his spec workspace {@code fix} with its label off, are his private
   * threads in {@code app}, each with Sail's note and the workspace its shared computer in Incus's
   * state; {@code try} still backs his older thread too. The ownerless workspace, dee's in a
   * project she could not see, and a thread's own computer stay as they were.
   */
  private void everyOwnedWorkspaceIsItsOwnersPrivateThread() throws Exception {
    assertEquals(
        "fix|restricted|bob|stopped|1|"
            + NOTE.formatted("fix")
            + "\ntry|restricted|bob|running|1|"
            + NOTE.formatted("try"),
        query(
            "SELECT t.title || '|' || t.visibility || '|' || f.handle || '|' || h.state || '|'"
                + " || h.shared || '|' || m.text FROM switched_workspaces s"
                + " JOIN threads t ON t.id = s.thread_id JOIN fdes f ON f.id = t.owner_id"
                + " JOIN thread_computers h ON h.thread_id = t.id"
                + " JOIN messages m ON m.thread_id = t.id AND m.seq = 1"
                + " WHERE m.author_id = 'sail' AND m.kind = 'note'"
                + " AND t.last_seq = 1 ORDER BY t.title"));
    assertEquals(
        "bob",
        query(
            "SELECT DISTINCT f.handle FROM thread_participants p"
                + " JOIN fdes f ON f.id = p.member_id"
                + " WHERE p.thread_id IN (SELECT thread_id FROM switched_workspaces)"),
        "each thread is its owner's alone");
    assertEquals(
        "running", query("SELECT state FROM thread_computers WHERE thread_id = 'th-older'"));
    assertEquals(
        "",
        rootOk(
                "python3 -I -c \"import json; print(*[i['config'].get('user.sail.spec', '') for i"
                    + " in json.load(open('"
                    + INSTANCES
                    + "')) if i['name'] == 'app-fix'])\"")
            .strip(),
        "the spec workspace's label is off");
  }

  /**
   * Every row the box held before the switch that the switch must not delete: its people, projects,
   * grants, the older channel, thread, message and computer, and the workspaces Incus holds.
   */
  private String held() throws Exception {
    return query(
            "SELECT 'fdes|' || COUNT(*) FROM fdes UNION ALL"
                + " SELECT 'projects|' || group_concat(name) FROM projects UNION ALL"
                + " SELECT 'grants|' || COUNT(*) FROM project_grants UNION ALL"
                + " SELECT 'older|' || COUNT(*) FROM threads WHERE id = 'th-older' UNION ALL"
                + " SELECT 'older-message|' || COUNT(*) FROM messages WHERE thread_id = 'th-older'"
                + " UNION ALL SELECT 'older-computer|' || COUNT(*) FROM thread_computers"
                + " WHERE thread_id = 'th-older' UNION ALL"
                + " SELECT 'ch-app|' || COUNT(*) FROM channels WHERE id = 'ch-app'")
        + "\ninstances|"
        + rootOk(
                "python3 -I -c \"import json; print(','.join(sorted(i['name'] for i in"
                    + " json.load(open('"
                    + INSTANCES
                    + "')))))\"")
            .strip();
  }

  private static String owned(String handle, String id) {
    return ", \\\"user.sail.owner\\\": \\\""
        + handle
        + "\\\", \\\"user.sail.owner_id\\\": \\\""
        + id
        + "\\\"";
  }

  /** Workspace {@code name} of {@code project} as Incus lists one, written for a shell's quotes. */
  private static String workspace(String project, String name, String status, String more) {
    return workspace(project, name, status, more, "2020-01-01T08:00:00.123456789Z");
  }

  /** As {@link #workspace(String, String, String, String)}, made by Incus at {@code made}. */
  private static String workspace(
      String project, String name, String status, String more, String made) {
    return ("{\\\"name\\\": \\\"%s-%s\\\", \\\"status\\\": \\\"%s\\\", \\\"type\\\": \\\"container\\\","
            + " \\\"created_at\\\": \\\""
            + made
            + "\\\","
            + " \\\"config\\\": {\\\"user.sail.project\\\": \\\"%s\\\","
            + " \\\"user.sail.workspace\\\": \\\"%s\\\", \\\"user.sail.ready\\\":"
            + " \\\"1762941601000\\\"%s}}")
        .formatted(project, name, status, project, name, more);
  }

  /** The handles of the active members of project {@code project}'s channel, in order. */
  private String membersOf(String project) throws Exception {
    return query(
        "SELECT group_concat(handle) FROM (SELECT f.handle FROM channel_environments e"
            + " JOIN channel_members m ON m.channel_id = e.channel_id"
            + " JOIN fdes f ON f.id = m.member_id"
            + " WHERE e.project = '"
            + project
            + "' AND m.left_at IS NULL ORDER BY f.handle)");
  }

  private long count(String sql) throws Exception {
    return Long.parseLong(query(sql));
  }

  private boolean booted() {
    try {
      var state = root("systemctl is-system-running --wait").stdout().strip();
      return state.equals("running") || state.equals("degraded");
    } catch (Exception e) {
      throw new AssertionError(e);
    }
  }

  /**
   * Waits for sail-api's current run to log that it is listening, after the switch's first pass.
   */
  private void awaitListening() {
    UserUnitFixture.await(
        () -> {
          try {
            return root("journalctl -o cat --no-pager _SYSTEMD_INVOCATION_ID=$(systemctl show -p"
                    + " InvocationID --value sail-api) | grep -q listening")
                .ok();
          } catch (Exception e) {
            throw new AssertionError(e);
          }
        },
        "sail-api to log that it is listening");
  }

  private String journal() {
    try {
      return "\n--- journal ---\n"
          + root("journalctl -o short-precise --no-pager -n 200 -u sail-api").stdout();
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
