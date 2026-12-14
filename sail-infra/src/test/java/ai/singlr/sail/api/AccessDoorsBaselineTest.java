/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.access.baseline.Baseline;
import ai.singlr.sail.access.baseline.Cast;
import ai.singlr.sail.access.baseline.Corpus;
import ai.singlr.sail.access.baseline.World;
import ai.singlr.sail.commands.SessionClient;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.SpecStatus;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.HostAccess;
import ai.singlr.sail.engine.HostToken;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.WorkspaceOwner;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.pty.PtyChildShim;
import ai.singlr.sail.pty.PtyEvents;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySessionHost;
import ai.singlr.sail.pty.SdNotify;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.EventStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.SpecStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.SyncConflicts;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import java.util.function.Predicate;
import java.util.function.Supplier;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * A1's snapshot, door half: every check a door makes before, beside or instead of the journal
 * answers as the snapshot records it ({@link Baseline}, {@code infra-doors}). The {@link World} of
 * the core corpora is served by the operations every router calls, built as production builds them,
 * on ada's box, whose shell lists no container and runs nothing else; each member of the {@link
 * Cast} a door binds — the host CLI, the box credential in a project container, an HTTP token, a
 * run's and a room's agent — asks each door, rehearsed so the box is left as it was. A door that
 * takes the box it answers on is asked on ada's box and on bob's. A refusal is its door's code,
 * HTTP status, message and remedy; a success its response type and every id it shows, so a read's
 * audience is recorded with it ({@link #shown}). A door asked directly, rather than through the
 * operations, is asked only by whom production lets reach it ({@link Door#reaches}).
 *
 * <p>It lives beside the routers because the requests they parse are theirs alone; each is built by
 * the router's own parser.
 */
@Timeout(value = 600, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class AccessDoorsBaselineTest {

  private static final Set<Actor.Lane> DOOR_LANES =
      Set.of(
          Actor.Lane.CLI, Actor.Lane.API, Actor.Lane.CONTAINER, Actor.Lane.AGENT, Actor.Lane.ROOM);

  /**
   * What a prune prints when it erases inside a rehearsal: collecting what it erased needs the
   * connection the rehearsal holds, and the rehearsal leaves nothing behind to collect.
   */
  private static final String UNCOLLECTED =
      "  [prune] erased, but could not collect its content; 'sail sync gc' frees it: Take blob"
          + " retention before opening a transaction, not inside one";

  private static final List<String> BOXES = List.of(Cast.OWNER, Cast.OTHER);

  private static final List<String> RUNS =
      List.of(
          Cast.ADA_RUN,
          Cast.BOB_RUN,
          Cast.ADA_ROOM_RUN,
          World.ADHOC_RUN,
          World.BETA_RUN,
          World.HANDED_OVER_RUN,
          "019fee00-0000-7000-8000-00000000dead");

  @TempDir Path tempDir;

  /**
   * One door: what is asked, and how, and who {@code reaches} it. A door asked directly is reached
   * only with a subject its caller reads: production reads the subject in the caller's scope first,
   * or only the box's operator, who sees every project, asks it. A subject outside the caller's
   * scope never reaches it, so the corpus holds no such cell.
   */
  private record Door(String label, Ask ask, Predicate<Actor> reaches) {

    Door(String label, Ask ask) {
      this(label, ask, actor -> true);
    }
  }

  /** A door's question, which may answer, refuse, or fail. */
  @FunctionalInterface
  private interface Ask {
    Object ask(SailOperations operations) throws Exception;
  }

  @Test
  void everyDoorAnswersAsTheBaselineRecords() throws IOException {
    try (var world = new World();
        var bus = new EventBus();
        var operations =
            TestControlPlane.on(
                OperationsFactory.create(
                    world.db,
                    workspacesOfAcme(world, new ScriptedShellExecutor())
                        .onOk("incus list", "[]")
                        .onOk("incus storage list", "[{\"name\": \"tank\", \"driver\": \"zfs\"}]"),
                    bus,
                    SyncScheduler.disabled(),
                    SessionYield.NONE),
                world.db,
                tempDir,
                new SyncConfig(SyncConfig.ROLE_MAIN, null, Cast.OWNER))) {
      var corpus = new Corpus(world.minted());
      var doors = doors(world);
      var printed =
          World.stderrOf(
              () -> {
                for (var member : Cast.everyone()) {
                  if (!DOOR_LANES.contains(member.actor().lane())) {
                    continue;
                  }
                  for (var door : doors) {
                    if (!door.reaches().test(member.actor())) {
                      continue;
                    }
                    corpus.put(
                        door.label() + " as " + member.label(),
                        world.rehearse(member.actor(), () -> answer(door, operations)));
                  }
                }
              });
      assertEquals(
          List.of(),
          printed.lines().filter(line -> !line.equals(UNCOLLECTED)).toList(),
          "a door prints nothing but what its rehearsal leaves uncollected");
      channelDoors(world, tickets(world, corpus), corpus);
      Baseline.check("infra-doors", corpus);
    }
  }

  /**
   * Acme's workspaces on the box, as Incus lists them: {@code try}, the owner's; {@code spare}, the
   * other member's; {@code loose}, made by hand and no one's. Each running, holding nothing, and
   * stopped or deleted when asked.
   */
  private static ScriptedShellExecutor workspacesOfAcme(World world, ScriptedShellExecutor incus) {
    return workspacesOfAcme(world, incus, List.of());
  }

  /** As {@link #workspacesOfAcme(World, ScriptedShellExecutor)}, with {@code more} listed too. */
  private static ScriptedShellExecutor workspacesOfAcme(
      World world, ScriptedShellExecutor incus, List<String> more) {
    var fdes = new FdeStore(world.db);
    var all = new ArrayList<String>(more);
    all.add(TestWorkspaces.currentTemplate(ProjectReader.ofCatalog(world.projects), "acme"));
    for (var workspace : WORKSPACES.entrySet()) {
      var owner = workspace.getValue();
      var listed =
          workspace(
              workspace.getKey(),
              owner.isBlank() ? "" : owner,
              owner.isBlank() ? "" : fdes.byHandle(owner).orElseThrow().id());
      all.add(listed);
      incus.onOk("incus list ^acme-" + workspace.getKey() + "$", "[" + listed + "]");
      incus.onOk("incus query /1.0/instances/acme-" + workspace.getKey(), listed);
    }
    return incus
        .onOk("incus list ^acme-", "[]")
        .onFail("incus query /1.0/instances/acme-", "Error: Instance not found")
        .onOk("incus snapshot list acme--tmpl --format json", TestWorkspaces.V1)
        .onOk("incus operation list --format json", "[]")
        .onOk("incus copy acme--tmpl", "")
        .onOk("incus start acme-", "")
        .onOk("incus config set acme-", "")
        .onOk("incus config device add acme-", "")
        .onOk("incus file push", "")
        .onOk("incus exec acme-", "")
        .onOk("incus stop acme-", "")
        .onOk("incus delete acme-", "")
        .onOk("incus list --format json", "[" + String.join(",", all) + "]");
  }

  /** Acme's workspaces by name, each to its owner's handle: blank for no one's. */
  private static final Map<String, String> WORKSPACES =
      Map.of("try", Cast.OWNER, "spare", Cast.OTHER, "loose", "");

  /**
   * Workspace {@code name} of acme, running, owned by {@code owner} by id {@code id}: none for no
   * one's.
   */
  private static String workspace(String name, String owner, String id) {
    return """
        {"name": "acme-%s", "status": "Running", "type": "container",
         "config": {"user.sail.project": "acme", "user.sail.workspace": "%s",
                    "user.sail.ready": "1762941601000"%s},
         "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}"""
        .formatted(
            name,
            name,
            owner.isBlank()
                ? ""
                : ", \"user.sail.owner\": \"%s\", \"user.sail.owner_id\": \"%s\""
                    .formatted(owner, id));
  }

  /**
   * The workspace doors on acme's: make one's own, and start, stop and delete each of the owner's,
   * the other member's and no one's, and one that is not there, and ask what can start in each.
   */
  private static void workspaceDoors(List<Door> doors) {
    doors.add(new Door("make a workspace of acme", ops -> ops.createWorkspace("acme", "new")));
    for (var name : List.of("try", "spare", "loose", "ghost")) {
      var which = "workspace " + name + " of acme";
      doors.add(new Door("start " + which, ops -> ops.startWorkspace("acme", name)));
      doors.add(new Door("stop " + which, ops -> ops.stopWorkspace("acme", name)));
      doors.add(new Door("delete " + which, ops -> ops.deleteWorkspace("acme", name, false)));
      doors.add(
          new Door(
              "ask what can start in " + which,
              ops -> ops.workspaceAgents("acme", name, true, true)));
    }
  }

  /**
   * N1: the workspace doors on a node whose own person is {@code keeper} (the cast's owner, a
   * member, and its admin), asked by that person and by another member holding a token there, on
   * every lane they come in by: acme's {@code try}, the owner's by id; {@code loose}, no one's;
   * {@code reused}, labelled for another person of the keeper's handle; and {@code gone}, for a
   * person this box does not hold. The last two are no one's to act on, the keeper's included.
   */
  private static void nodeWorkspaceDoors(World world, List<Door> doors, String keeper) {
    var reused = workspace("reused", keeper, "fde_another_" + keeper);
    var gone = workspace("gone", "zed", "fde_zed");
    var incus = new ScriptedShellExecutor();
    incus
        .onOk("incus list ^acme-reused$", "[" + reused + "]")
        .onOk("incus list ^acme-gone$", "[" + gone + "]")
        .onOk("incus query /1.0/instances/acme-reused", reused)
        .onOk("incus query /1.0/instances/acme-gone", gone)
        .onOk("incus storage list", "[{\"name\": \"tank\", \"driver\": \"zfs\"}]");
    SailOperations node;
    try {
      node =
          TestControlPlane.on(
              OperationsFactory.create(
                  world.db,
                  workspacesOfAcme(world, incus, List.of(reused, gone)),
                  null,
                  SyncScheduler.disabled(),
                  SessionYield.NONE),
              world.db,
              Files.createTempDirectory("sail-node-doors"),
              new SyncConfig(SyncConfig.ROLE_NODE, "sail@main", keeper, keeper + "-box"));
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
    Predicate<Actor> theNodes =
        actor -> keeper.equals(actor.handle()) || Cast.OTHER.equals(actor.handle());
    for (var name : List.of("try", "loose", "reused", "gone")) {
      var which = "workspace " + name + " of acme on " + keeper + "'s node";
      doors.add(new Door("start " + which, ops -> node.startWorkspace("acme", name), theNodes));
      doors.add(new Door("stop " + which, ops -> node.stopWorkspace("acme", name), theNodes));
      doors.add(
          new Door(
              "delete " + which + " with force",
              ops -> node.deleteWorkspace("acme", name, true),
              theNodes));
      doors.add(
          new Door(
              "ask what can start in " + which,
              ops -> node.workspaceAgents("acme", name, true, true),
              theNodes));
      doors.add(
          new Door(
              "decide a files ticket for " + which,
              ops -> {
                node.pty().admitFiles("acme", name, new PtyIdentity.Person(Actor.current()));
                return "admitted";
              },
              theNodes));
    }
  }

  private static List<Door> doors(World world) {
    var doors = new ArrayList<Door>();
    reads(world, doors);
    runs(world, doors);
    specs(world, doors);
    rooms(world, doors);
    projects(doors);
    workspaceDoors(doors);
    nodeWorkspaceDoors(world, doors, Cast.OWNER);
    nodeWorkspaceDoors(world, doors, Cast.ADMIN);
    events(world, doors);
    logins(doors);
    passkeys(doors);
    preferences(doors);
    return doors;
  }

  /**
   * The preference doors: one's own, which every person keeps and no agent or container credential
   * does, nor a credential that acts for no person; a commit email is kept for a project its person
   * reads.
   */
  private static void preferences(List<Door> doors) {
    doors.add(new Door("read my preferences", ops -> ops.preferences().read()));
    doors.add(
        new Door(
            "set my preferences",
            ops -> ops.preferences().keep(Map.of("session_form", "terminal"))));
    doors.add(
        new Door("read my commit email in acme", ops -> ops.preferences().commitEmail("acme")));
    doors.add(
        new Door(
            "set my commit email in acme",
            ops ->
                ops.preferences().keepCommitEmail("acme", Map.of("email", "me@client.example"))));
    doors.add(
        new Door(
            "clear my commit email in acme", ops -> ops.preferences().forgetCommitEmail("acme")));
  }

  /**
   * The passkey doors: one's own, which every person keeps and no agent or container credential
   * does. No passkey is enrolled on this box and the credential is no session, so a door that
   * passes Access lists none and removes none.
   */
  private static void passkeys(List<Door> doors) {
    doors.add(new Door("list my passkeys", ops -> ops.passkeys().list("sailtok_unknown")));
    doors.add(
        new Door(
            "remove a passkey",
            ops -> {
              ops.passkeys().remove("bm90LWVucm9sbGVk", "sailtok_unknown");
              return "removed";
            }));
  }

  /**
   * The login doors, a git token's among them: one's own, which every person keeps and no agent or
   * container credential does, and another person's, which only an admin lists or removes. No login
   * is stored on this box, whose database is in memory, so a door that passes Access answers what
   * is not there.
   */
  private static void logins(List<Door> doors) {
    doors.add(new Door("list my logins", ops -> ops.logins().list(null)));
    doors.add(
        new Door(
            "store my claude-code login",
            ops -> ops.logins().store("claude-code", "default", "api-key", "value", null)));
    doors.add(new Door("use my claude-code login", ops -> ops.logins().use("claude-code", "work")));
    doors.add(
        new Door(
            "remove my claude-code login",
            ops -> ops.logins().remove("claude-code", "work", null)));
    doors.add(new Door("list bob's logins", ops -> ops.logins().list(Cast.OTHER)));
    doors.add(
        new Door(
            "remove bob's claude-code login",
            ops -> ops.logins().remove("claude-code", "work", Cast.OTHER)));
  }

  /**
   * A ticket asked at the ticket door by each FDE of the roster, by a machine token and by the
   * host's own token, on main, where ada operates the box: to open a terminal in each project, and
   * to attach to ada's session and to one that does not exist; then, each over a ticket to open the
   * workspace, to start Claude Code there on a stored login and signed in inside, asked last so no
   * agent it starts is listed by an earlier row. The terminal host behind the door is the real one,
   * over loopback TCP, deciding each as it decides that open or attach; its sessions in a project
   * run {@code cat}, for want of an Incus. Asked after every other door and outside a rehearsal:
   * the host answers from its own threads, and each ask mints a credential. Last, with an edit of
   * acme's template open by the owner ({@link TemplateDoorRows#seatEditor}), a ticket to open a
   * terminal in that template for every asker.
   */
  private Seated tickets(World world, Corpus corpus) throws IOException {
    var roles =
        new RoleRule(
            () -> new SyncConfig(SyncConfig.ROLE_MAIN, null, Cast.OWNER), new FdeStore(world.db));
    var seated = seatThreadComputer(world);
    var incus =
        workspacesOfAcme(world, threadComputerOf(world, seated, new ScriptedShellExecutor()));
    var pty =
        new HostLanes.Pty(
            world.db,
            roles,
            new EventStore(world.db),
            new BoxInstances(new ScriptedShellExecutor()),
            TestWorkspaces.over(incus),
            project ->
                java.util.Optional.of(
                    TestDefinitions.yaml(
                        "name: "
                            + project
                            + "\nagent:\n  type: claude-code\n  install: [claude-code]\n")),
            handle ->
                WorkspaceOwner.of(
                    new FdeStore(world.db), handle, Cast.OWNER, java.util.Optional.empty()),
            incus);
    var socket = tempDir.resolve("pty.sock");
    var hostAccess = ai.singlr.sail.commands.PtyHostAccessOver.over(pty);
    try (var host =
        new PtySessionHost(
            socket,
            tempDir.resolve("sessions"),
            64 * 1024,
            pty::identity,
            new PtyAdmission() {
              @Override
              public void box(PtyIdentity.Person who) throws IOException {
                pty.admitBox(who);
              }

              @Override
              public void project(String project, PtyIdentity.Person who) throws IOException {
                pty.admitProject(project, who);
              }

              @Override
              public void project(String project, String workspace, PtyIdentity.Person who)
                  throws IOException {
                pty.admitProject(project, workspace, who);
              }

              @Override
              public void room(String room, String project, PtyIdentity.Person who)
                  throws IOException {
                pty.admitRoom(room, project, who);
              }

              @Override
              public void workspace(String project, String workspace, PtyIdentity.Person who)
                  throws IOException {
                hostAccess.workspace(project, workspace, who);
              }

              @Override
              public void files(String project, String workspace, PtyIdentity.Person who)
                  throws IOException {
                hostAccess.files(project, workspace, who);
              }

              @Override
              public java.util.Optional<ai.singlr.sail.store.LoginStore.Login> agent(
                  String project, String workspace, PtyMessage.Agent agent, PtyIdentity.Person who)
                  throws IOException {
                return pty.admitAgent(project, workspace, agent, who);
              }

              @Override
              public void handOver(
                  String project,
                  String workspace,
                  String file,
                  String lines,
                  PtyIdentity.Person who)
                  throws IOException {
                pty.handOver(project, workspace, file, lines, who);
              }
            },
            PtyEvents.NONE,
            "0.0.0-test",
            new PtySessionHost.Handoff(
                SdNotify.NONE,
                Map.of(),
                exit ->
                    Stream.concat(
                            PtyChildShim.onClassPath(exit).stream(),
                            Stream.of("sh", "-c", "exec cat", "container"))
                        .toList()),
            PtySessionHost.Network.listening(
                new InetSocketAddress(InetAddress.getLoopbackAddress(), 0),
                System::nanoTime,
                pty::holder))) {
      host.start();
      try (var unix = SessionClient.connect(socket, "")) {
        unix.create("lounge", List.of(), "/tmp", "acme", "", 80, 24);
      }
      var door =
          new TerminalTickets(
              new TerminalTickets.Host() {
                @Override
                public PtyMessage ticket(
                    String credential,
                    PtyMessage.TicketAction action,
                    String target,
                    String workspace)
                    throws IOException {
                  return SessionClient.ticket(socket, credential, action, target, workspace);
                }

                @Override
                public PtyMessage sessions(String credential) throws IOException {
                  return SessionClient.sessionsFor(socket, credential);
                }
              },
              host.tcpAddress().orElseThrow());
      var askers = new LinkedHashMap<String, String>();
      for (var fde :
          List.of(Cast.OWNER, Cast.OTHER, Cast.ADMIN, World.VIEWER_FDE, World.SCOPED_FDE)) {
        askers.put("fde " + fde, session(world, fde));
      }
      askers.put("a machine token", new TokenStore(world.db).create("corpus-ci", "admin").token());
      askers.put(
          "the host token", new TokenStore(world.db).create(HostToken.NAME, "admin").token());
      askers.put("ada's run credential", runCredential(world, Cast.ADA_RUN));
      askers.put("ada's room agent credential", runCredential(world, Cast.ADA_ROOM_RUN));
      for (var asker : askers.entrySet()) {
        for (var project : List.of("acme", "beta", "delta", "omega")) {
          var label = asker.getKey() + " asks a ticket to open a terminal in " + project;
          corpus.put(
              label,
              answer(
                  new Door(
                      label,
                      ops ->
                          door.issue(
                              asker.getValue(), Map.of("action", "open", "project", project))),
                  null));
        }
        for (var workspace :
            Stream.concat(Stream.of("try", "spare", "loose", "ghost"), THREAD_DOORS.stream())
                .toList()) {
          var label =
              asker.getKey()
                  + " asks a ticket to open a terminal in workspace "
                  + workspace
                  + " of acme";
          corpus.put(
              label,
              answer(
                  new Door(
                      label,
                      ops ->
                          door.issue(
                              asker.getValue(),
                              Map.of("action", "open", "project", "acme", "workspace", workspace))),
                  null));
        }
        for (var workspace :
            Stream.concat(Stream.of("try", "spare", "loose", "ghost"), THREAD_DOORS.stream())
                .toList()) {
          var label =
              asker.getKey()
                  + " asks a ticket to read the files of workspace "
                  + workspace
                  + " of acme";
          corpus.put(
              label,
              answer(
                  new Door(
                      label,
                      ops ->
                          readFiles(
                              door, host.tcpAddress().orElseThrow(), asker.getValue(), workspace)),
                  null));
        }
        for (var workspace : List.of("main", "try")) {
          var label = asker.getKey() + " lists the sessions in workspace " + workspace + " of acme";
          corpus.put(
              label,
              answer(
                  new Door(label, ops -> door.sessions(asker.getValue(), "acme", workspace, null)),
                  null));
        }
        var leftLabel =
            asker.getKey()
                + " asks a ticket to open a terminal in workspace t-gone of delta, its channel"
                + " left";
        corpus.put(
            leftLabel,
            answer(
                new Door(
                    leftLabel,
                    ops ->
                        door.issue(
                            asker.getValue(),
                            Map.of("action", "open", "project", "delta", "workspace", "t-gone"))),
                null));
        for (var session : List.of("lounge", "ghost")) {
          var label = asker.getKey() + " asks a ticket to attach to " + session;
          corpus.put(
              label,
              answer(
                  new Door(
                      label,
                      ops ->
                          door.issue(
                              asker.getValue(), Map.of("action", "attach", "session", session))),
                  null));
        }
      }
      threadFiles(world, roles, seated, door, askers, corpus);
      for (var asker : askers.entrySet()) {
        for (var workspace :
            Stream.concat(Stream.of("try", "spare", "loose"), THREAD_DOORS.stream()).toList()) {
          for (var agent :
              List.of(
                  new PtyMessage.Agent("claude-code", "bypassPermissions", false, false),
                  new PtyMessage.Agent("claude-code", "default", true, false))) {
            var label =
                asker.getKey()
                    + " starts Claude Code "
                    + (agent.inside() ? "signed in inside" : "on a stored login")
                    + " in workspace "
                    + workspace
                    + " of acme";
            var session = "agent-" + (++started);
            corpus.put(
                label,
                answer(
                    new Door(
                        label,
                        ops ->
                            startAgent(
                                door,
                                host.tcpAddress().orElseThrow(),
                                asker.getValue(),
                                workspace,
                                agent,
                                session)),
                    null));
          }
        }
      }
      TemplateDoorRows.seatEditor(world, seated.channel());
      for (var asker : askers.entrySet()) {
        var label = asker.getKey() + " asks a ticket to open a terminal in the template of acme";
        corpus.put(
            label,
            answer(
                new Door(
                    label,
                    ops ->
                        door.issue(
                            asker.getValue(),
                            Map.of(
                                "action",
                                "open",
                                "project",
                                "acme",
                                "workspace",
                                PtyMessage.TEMPLATE_PLACE))),
                null));
      }
    }
    return seated;
  }

  private int started;

  /**
   * V5 rule 5: a channel of acme's Environment whose member {@link World#SCOPED_FDE}, granted beta
   * alone, owns a thread with its own computer and another with none, and the owner a member too.
   */
  private record Seated(
      String channel, String thread, String computer, String bare, String leftThread) {}

  /** The workspaces the thread computer rows are asked of: the seated, the left, sam's own. */
  private static final List<String> THREAD_DOORS = List.of("t-lab", "sam-own");

  private static Seated seatThreadComputer(World world) {
    var log = new StreamLog(world.db, StreamLog.Listener.NONE);
    var fdes = new FdeStore(world.db);
    var sam = fdes.byHandle(World.SCOPED_FDE).orElseThrow().id();
    var ada = fdes.byHandle(Cast.OWNER).orElseThrow().id();
    var channels = new ChannelStore(world.db, log);
    var channel = channels.createChannel(sam, "c-lab", "lab").value().id();
    new EnvironmentStore(world.db, log, InstantSource.system()).link(channel, "acme");
    channels.addMember(sam, channel, ada);
    var threads = new ThreadStore(world.db, log);
    var thread =
        threads
            .createThread(
                sam, channel, "t-lab", "Lab", "Hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    var bare =
        threads
            .createThread(
                sam, channel, "t-bare", "Bare", "Hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    var computer = "t-lab";
    var computers = new ComputerStore(world.db, log, InstantSource.system());
    var begun = computers.begin(sam, thread, List.of(computer), ComputerRules.RUNNING_CAP, true);
    computers.ran(thread, begun.value().attempt(), "v1");
    var left = channels.createChannel(sam, "c-left", "left").value().id();
    new EnvironmentStore(world.db, log, InstantSource.system()).link(left, "delta");
    channels.addMember(sam, left, ada);
    var leftThread =
        threads
            .createThread(
                sam, left, "t-left", "Left", "Hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    computers.begin(sam, leftThread, List.of("t-gone"), ComputerRules.RUNNING_CAP, true);
    channels.removeMember(sam, left, sam);
    var bob = fdes.byHandle(Cast.OTHER).orElseThrow().id();
    var web = channels.createChannel(bob, "c-web", "web").value().id();
    new EnvironmentStore(world.db, log, InstantSource.system()).link(web, "beta");
    return new Seated(channel, thread, computer, bare, leftThread);
  }

  /**
   * {@code incus} answering for {@code seated}'s computer, labelled its owner's and its thread's.
   */
  private static ScriptedShellExecutor threadComputerOf(
      World world, Seated seated, ScriptedShellExecutor incus) {
    var sam = new FdeStore(world.db).byHandle(World.SCOPED_FDE).orElseThrow().id();
    var listed =
        workspace(seated.computer(), World.SCOPED_FDE, sam)
            .replace(
                "\"user.sail.owner\"",
                "\"user.sail.thread\": \"" + seated.thread() + "\", \"user.sail.owner\"");
    var gone =
        workspace("t-gone", World.SCOPED_FDE, sam)
            .replace("acme", "delta")
            .replace(
                "\"user.sail.owner\"",
                "\"user.sail.thread\": \"" + seated.leftThread() + "\", \"user.sail.owner\"");
    var own = workspace("sam-own", World.SCOPED_FDE, sam);
    for (var instance :
        Map.of("acme-t-lab", listed, "delta-t-gone", gone, "acme-sam-own", own).entrySet()) {
      incus
          .onOk("incus list ^" + instance.getKey() + "$", "[" + instance.getValue() + "]")
          .onOk("incus query /1.0/instances/" + instance.getKey(), instance.getValue());
    }
    return incus;
  }

  /**
   * V5 rule 5's two doors of the messaging routes, asked by each person of the roster as the role
   * rule makes them: the Environment of the seated channel read, and a computer started for the
   * thread of its member granted beta alone that has none; and V8 rule 16's three of its running
   * computer: its stop, and once stopped, the look at what it holds and its delete. Each rehearsed,
   * so nothing it writes stays. Then the doors of that channel's template ({@link
   * TemplateDoorRows#ask}).
   */
  private static void channelDoors(World world, Seated seated, Corpus corpus) {
    var roles =
        new RoleRule(
            () -> new SyncConfig(SyncConfig.ROLE_MAIN, null, Cast.OWNER), new FdeStore(world.db));
    var log = new StreamLog(world.db, StreamLog.Listener.NONE);
    var environments = new EnvironmentStore(world.db, log, InstantSource.system());
    var computers = new ComputerStore(world.db, log, InstantSource.system());
    var box = new FakeComputers();
    var place = new ComputerMaker.Place("acme", seated.computer());
    box.running.put(place, false);
    box.threads.put(place, seated.thread());
    var starts =
        new ComputerStarts(
            computers,
            box,
            id -> Optional.empty(),
            ComputerRules.RUNNING_CAP,
            task -> {},
            thread -> {},
            () -> false);
    var ends =
        new ComputerEnds(
            computers,
            box,
            starts,
            new ComputerLifecycle(computers, box, starts, InstantSource.system()),
            (o, p, w, t) -> true,
            task -> {});
    for (var fde :
        List.of(Cast.OWNER, Cast.OTHER, Cast.ADMIN, World.VIEWER_FDE, World.SCOPED_FDE)) {
      var person = new FdeStore(world.db).byHandle(fde).orElseThrow().id();
      var actor = roles.principal(RoleRule.Credential.person(fde, Actor.Lane.API)).orElseThrow();
      corpus.put(
          "fde " + fde + " reads the Environment of channel lab",
          world.rehearse(
              actor,
              () ->
                  messaging(
                      () ->
                          "ok set_up "
                              + environments
                                  .read(person, seated.channel(), NOTHING_KNOWN)
                                  .value()
                                  .get("set_up"))));
      corpus.put(
          "fde " + fde + " starts the computer of the bare thread of channel lab",
          world.rehearse(
              actor,
              () ->
                  messaging(
                      () -> "ok begun " + starts.start(person, seated.bare()).value().begun())));
      corpus.put(
          "fde " + fde + " stops the computer of the thread of channel lab",
          world.rehearse(
              actor,
              () ->
                  messaging(
                      () -> "ok begun " + ends.stop(person, seated.thread()).value().begun())));
      corpus.put(
          "fde " + fde + " looks at what the stopped computer of the thread of channel lab holds",
          world.rehearse(
              actor,
              () -> {
                stopped(world, seated);
                return messaging(
                    () ->
                        "ok holds nothing "
                            + ends.holdings(person, seated.thread())
                                .value()
                                .get("repositories")
                                .equals(List.of()));
              }));
      corpus.put(
          "fde " + fde + " deletes the stopped computer of the thread of channel lab",
          world.rehearse(
              actor,
              () -> {
                stopped(world, seated);
                return messaging(
                    () -> "ok begun " + ends.delete(person, seated.thread(), null).value().begun());
              }));
    }
    TemplateDoorRows.ask(world, roles, seated.channel(), corpus);
  }

  /** The seated thread's running computer told stopped, as a stop leaves it. */
  private static void stopped(World world, Seated seated) {
    new ComputerStore(
            world.db, new StreamLog(world.db, StreamLog.Listener.NONE), InstantSource.system())
        .moved(seated.thread(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
  }

  /**
   * {@code POST /v1/threads/{t}/files:ticket} of the seated thread, whose running computer is sam's
   * (scoped to beta alone, so membership of the channel is his grant, rule 5), asked by each person
   * of the roster holding their own session: issued to its owner, refused to anyone else in the
   * route's words, before the host is asked. Asked outside a rehearsal, whose write lock the host's
   * own reads of the box would wait on: a files ticket writes nothing.
   */
  private static void threadFiles(
      World world,
      RoleRule roles,
      Seated seated,
      TerminalTickets door,
      Map<String, String> askers,
      Corpus corpus) {
    var log = new StreamLog(world.db, StreamLog.Listener.NONE);
    var stores = MessagingRouter.Stores.open(world.db);
    var turns = MessagingRouter.Turns.none(stores);
    var threads =
        new ThreadComputers(
            new ComputerStore(world.db, log, InstantSource.system()),
            new FdeStore(world.db),
            Optional.of(door),
            new HoldingTurns(turns));
    for (var fde :
        List.of(Cast.OWNER, Cast.OTHER, Cast.ADMIN, World.VIEWER_FDE, World.SCOPED_FDE)) {
      var person = new FdeStore(world.db).byHandle(fde).orElseThrow().id();
      var actor = roles.principal(RoleRule.Credential.person(fde, Actor.Lane.API)).orElseThrow();
      corpus.put(
          "fde " + fde + " asks the files ticket of the thread of channel lab",
          Acting.by(
              actor,
              () ->
                  messaging(
                      () -> {
                        var ticket =
                            threads.files(person, askers.get("fde " + fde), seated.thread());
                        return "ok issued " + (ticket.ticket() != null);
                      })));
    }
  }

  /**
   * Turns that hold every thread's computer, as the box's Incus labels the seated one: the files
   * ticket route then asks the terminal host, which decides it.
   */
  private record HoldingTurns(MessagingRouter.Turns none) implements MessagingRouter.Turns {
    @Override
    public void posted(String threadId, String authorId, boolean now) {}

    @Override
    public void settle() {}

    @Override
    public boolean holds(String ownerId, String project, String workspace, String threadId) {
      return true;
    }

    @Override
    public ComputerDoors computers() {
      return none.computers();
    }

    @Override
    public Positioned<ThreadStore.Thread> interrupt(String personId, String threadId) {
      return none.interrupt(personId, threadId);
    }

    @Override
    public Map<String, Object> turnOf(ThreadStore.Thread thread) {
      return Map.of();
    }

    @Override
    public ThreadTurns.Steps steps(String personId, String threadId, String messageId, long after) {
      return none.steps(personId, threadId, messageId, after);
    }

    @Override
    public ChannelStore.Flagged<Created<ThreadMessages.Message>> answer(
        String personId, String threadId, String messageId, String clientId, ChatWire.Reply reply) {
      return none.answer(personId, threadId, messageId, clientId, reply);
    }
  }

  /** What a box with no container engine knows of a project beside its definition. */
  private static final EnvironmentStore.Facts NOTHING_KNOWN =
      new EnvironmentStore.Facts() {
        @Override
        public Optional<EnvironmentStore.Template> template(
            String project, ProjectDefinition definition) {
          return Optional.of(EnvironmentStore.Template.unavailable());
        }

        @Override
        public Optional<EnvironmentStore.Sizing> sizing(String project) {
          return Optional.empty();
        }

        @Override
        public void resizes(String project, ProjectDefinition.Resources from) {}

        @Override
        public Optional<EnvironmentStore.Failure> failure(String project) {
          return Optional.empty();
        }

        @Override
        public void asks(String project, String builder, Instant at) {}
      };

  /** A messaging door's answer, or its refusal in its own words. */
  static String messaging(Supplier<String> door) {
    try {
      return door.get();
    } catch (MessagingNotFoundException
        | MessagingRefusedException
        | MessagingConflictException refused) {
      return "denied " + refused.getClass().getSimpleName() + " " + refused.getMessage();
    } catch (ApiException refused) {
      return Corpus.denied(
          code(refused.failure().errorCode()), refused.failure().fullError(), refused.remedy());
    }
  }

  /**
   * An agent asked of the terminal host over a ticket to open a terminal in {@code workspace} of
   * acme, as an app asks it: started, or refused by the host in its own words.
   */
  private static String startAgent(
      TerminalTickets door,
      InetSocketAddress host,
      String credential,
      String workspace,
      PtyMessage.Agent agent,
      String session)
      throws IOException {
    var ticket =
        door.issue(credential, Map.of("action", "open", "project", "acme", "workspace", workspace))
            .ticket();
    try (var channel = java.nio.channels.SocketChannel.open(host)) {
      ai.singlr.sail.pty.PtyWire.handshake(channel, channel);
      ai.singlr.sail.pty.PtyWire.write(channel, new PtyMessage.Hello(ticket));
      if (!(ai.singlr.sail.pty.PtyWire.read(channel) instanceof PtyMessage.Welcome)) {
        throw new IOException("the ticket was not welcomed");
      }
      ai.singlr.sail.pty.PtyWire.write(
          channel,
          new PtyMessage.Create(session, List.of(), "/", "acme", "", 80, 24, workspace, agent));
      return switch (ai.singlr.sail.pty.PtyWire.read(channel)) {
        case PtyMessage.Ok ok -> "started";
        case PtyMessage.Err err -> throw Remedied.io(err.reason(), err.remedy());
        case PtyMessage other -> throw new IOException("the host answered " + other);
      };
    }
  }

  /**
   * A files ticket to {@code workspace} of acme, asked and presented as an app does, so it holds no
   * place among the asker's unpresented tickets: welcomed, or refused in the host's words.
   */
  private static String readFiles(
      TerminalTickets door, InetSocketAddress host, String credential, String workspace)
      throws IOException {
    var ticket =
        door.issue(credential, Map.of("action", "files", "project", "acme", "workspace", workspace))
            .ticket();
    try (var channel = java.nio.channels.SocketChannel.open(host)) {
      ai.singlr.sail.pty.PtyWire.handshake(channel, channel);
      ai.singlr.sail.pty.PtyWire.write(channel, new PtyMessage.Hello(ticket));
      return ai.singlr.sail.pty.PtyWire.read(channel) instanceof PtyMessage.Welcome
          ? "welcomed"
          : "not welcomed";
    }
  }

  private static void reads(World world, List<Door> doors) {
    doors.add(new Door("list specs", ops -> ops.globalSpecs(SpecStore.SpecFilter.all())));
    doors.add(
        new Door(
            "list measures",
            ops -> measured(ops.listMeasures(SpecStore.SpecFilter.all(), null, null))));
    doors.add(new Door("list rooms", ops -> ops.rooms(null)));
    doors.add(new Door("list runs", ops -> ops.runs(null, null)));
    doors.add(new Door("list projects", Operations::projects));
    doors.add(
        new Door(
            "read changes",
            ops -> {
              var feed = ops.changes();
              var newest = feed.newest();
              var beginning = newest.substring(0, newest.indexOf('.')) + ".0.0";
              return feed.page(ChangeFeed.Ask.of(Map.of("since", beginning, "limit", "500")));
            }));
    doors.add(
        new Door(
            "wake changes",
            ops -> {
              ops.changes().wake();
              return Map.of("woken", true);
            }));
    for (var project : List.of("acme", "beta", "omega")) {
      doors.add(new Door("list specs of " + project, ops -> ops.specs(project)));
      doors.add(new Door("list rooms of " + project, ops -> ops.rooms(project)));
      doors.add(new Door("list runs of " + project, ops -> ops.runs(project, null)));
      doors.add(new Door("read project " + project, ops -> ops.project(project)));
      doors.add(new Door("read definition of " + project, ops -> ops.projectDefinition(project)));
      doors.add(new Door("list files of " + project, ops -> ops.projectFiles(project).list()));
    }
    for (var spec : List.of("s-ada", "s-beta", "s-gone", "ghost")) {
      doors.add(new Door("read spec " + spec, ops -> ops.globalSpec(spec)));
      doors.add(new Door("list reviews of " + spec, ops -> ops.reviewsForSpec(spec)));
      doors.add(new Door("read measures of " + spec, ops -> ops.specMeasures(spec)));
    }
    for (var room : List.of("lobby", "b-room", "s-ada", "ghost")) {
      doors.add(new Door("read room " + room, ops -> ops.room(room)));
      doors.add(
          new Door("read messages of " + room, ops -> ops.roomMessages(room, null, null, 100)));
    }
    for (var run : RUNS) {
      doors.add(new Door("read run " + run, ops -> ops.run(run)));
    }
    var review = world.id("review-ada");
    doors.add(new Door("read review review-ada", ops -> ops.reviewDetail(review)));
  }

  /** A listing of measures as the specs it lists, which name their spec by {@code spec_id}. */
  private static Object measured(Result<SpecMeasuresList> listed) {
    return listed instanceof Result.Success<SpecMeasuresList>(var listing, _)
        ? "SpecMeasuresList "
            + String.join(
                ", ", listing.specs().stream().map(SpecMeasures::specId).sorted().toList())
        : listed;
  }

  private static void runs(World world, List<Door> doors) {
    for (var box : BOXES) {
      for (var run : RUNS) {
        doors.add(
            new Door(
                "read log of " + run + " on " + box + "'s box", ops -> ops.runLog(run, 10, box)));
        doors.add(new Door("stop " + run + " on " + box + "'s box", ops -> ops.stopRun(run, box)));
      }
      var adHoc = "ada's ad-hoc run on bob's box";
      doors.add(
          new Door(
              "read log of " + adHoc + " on " + box + "'s box",
              ops -> ops.runLog(onBobsBox(world), 10, box)));
      doors.add(
          new Door(
              "stop " + adHoc + " on " + box + "'s box",
              ops -> ops.stopRun(onBobsBox(world), box)));
    }
  }

  /**
   * Ada's ad-hoc run, as bob's box ran it: it acts for ada and was executed by bob's box, which is
   * one of its owners too.
   */
  private static String onBobsBox(World world) {
    world.db.execute("UPDATE runs SET node = ? WHERE id = ?", Cast.OTHER, World.ADHOC_RUN);
    return World.ADHOC_RUN;
  }

  private static void specs(World world, List<Door> doors) {
    for (var box : BOXES) {
      for (var spec : List.of("s-ada", "s-bob", "s-open-ada", "s-busy", "s-beta")) {
        var project = world.box.specs.findById(spec).orElseThrow().project();
        doors.add(
            new Door(
                "dispatch " + spec + " on " + box + "'s box",
                ops -> dispatchAdmission(world, spec, box),
                actor -> actor.scope().admits(project)));
      }
    }
    for (var spec :
        List.of(
            "s-archived",
            "s-archived-bob",
            "s-archived-busy",
            "s-ada",
            "s-beta",
            "s-gone",
            "ghost")) {
      doors.add(
          new Door(
              "prune " + spec,
              ops ->
                  ops.pruneSpecs(
                      PruneRequest.fromMap(Map.of("ids", List.of(spec), "dry_run", false)))));
    }
    doors.add(
        new Door(
            "prune by policy",
            ops ->
                ops.pruneSpecs(
                    PruneRequest.fromMap(
                        Map.of(
                            "policy",
                            Map.of("statuses", List.of("archived"), "older_than_days", 0),
                            "dry_run",
                            false)))));
    doors.add(
        new Door(
            "create spec s-new in acme",
            ops -> ops.createGlobalSpec(created("s-new", "acme", null))));
    doors.add(
        new Door(
            "create spec s-beta in acme",
            ops -> ops.createGlobalSpec(created("s-beta", "acme", null))));
    doors.add(
        new Door(
            "create spec s-new in beta",
            ops -> ops.createGlobalSpec(created("s-new", "beta", null))));
    doors.add(
        new Door(
            "create spec b-room in acme",
            ops -> ops.createGlobalSpec(created("b-room", "acme", null))));
    doors.add(
        new Door(
            "create spec s-new born in b-room",
            ops -> ops.createGlobalSpec(created("s-new", "acme", "b-room"))));
    doors.add(
        new Door(
            "create spec s-new born in den",
            ops -> ops.createGlobalSpec(created("s-new", "acme", "den"))));
    for (var spec : List.of("s-ada", "s-busy", "s-open-ada", "s-beta")) {
      doors.add(
          new Door(
              "retitle spec " + spec,
              ops -> ops.updateGlobalSpec(spec, updated(Map.of("title", "retitled")))));
      doors.add(
          new Door(
              "assign spec " + spec + " to bob",
              ops -> ops.updateGlobalSpec(spec, updated(Map.of("assignee", Cast.OTHER)))));
      doors.add(new Door("delete spec " + spec, ops -> ops.deleteGlobalSpec(spec)));
    }
    for (var spec : List.of("s-ada", "s-beta")) {
      doors.add(
          new Door(
              "resolve the conflict of spec " + spec,
              ops ->
                  ops.resolveConflict(
                      "spec", spec, new Resolution(Resolution.Strategy.MINE, null))));
    }
    for (var strategy : Resolution.Strategy.values()) {
      if (strategy != Resolution.Strategy.MERGE) {
        doors.add(
            new Door(
                "resolve an open conflict of spec s-ada as " + strategy,
                ops -> {
                  parkConflict(world, "spec", "s-ada");
                  return ops.resolveConflict("spec", "s-ada", new Resolution(strategy, null));
                }));
      }
    }
    doors.add(
        new Door(
            "resolve an open conflict of file acme/notes.md as MINE",
            ops -> {
              parkConflict(world, "file", "acme/notes.md");
              return ops.resolveConflict(
                  "file", "acme/notes.md", new Resolution(Resolution.Strategy.MINE, null));
            }));
    doors.add(
        new Door(
            "resolve a conflict of spec s-ada parked before conflicts kept main's revision",
            ops -> {
              parkConflict(world, "spec", "s-ada");
              world.db.execute("UPDATE sync_conflicts SET remote_rev = NULL, remote_author = NULL");
              return ops.resolveConflict(
                  "spec", "s-ada", new Resolution(Resolution.Strategy.MINE, null));
            }));
    var review = world.id("review-ada");
    var finding = world.id("finding-ada");
    doors.add(new Door("approve review-ada", ops -> ops.approveReview(review)));
    doors.add(new Door("dismiss finding-ada", ops -> ops.dismissFinding(review, finding)));
  }

  private static void rooms(World world, List<Door> doors) {
    for (var conversation : List.of("lobby", "b-room", "s-ada", "s-beta", "ghost")) {
      doors.add(new Door("send a heartbeat for " + conversation, ops -> ops.attend(conversation)));
    }
    for (var room : List.of("lobby", "den", "hall", "s-ada", "b-room")) {
      doors.add(
          new Door(
              "post in " + room,
              ops ->
                  ops.postRoomMessage(
                      room,
                      SpecMessageRequest.fromMap(Map.of("body", "hi")),
                      Actor.current().handle())));
      for (var box : BOXES) {
        doors.add(
            new Door(
                "seat an agent in " + room + " on " + box + "'s box",
                ops ->
                    ops.addRoomMember(
                        room, EngageRequest.fromMap(Map.of("agent", "claude-code")), box)));
        doors.add(
            new Door(
                "unseat the agent of " + room + " on " + box + "'s box",
                ops -> ops.removeRoomMember(room, box)));
      }
      doors.add(new Door("delete room " + room, ops -> ops.deleteRoom(room)));
    }
    seatings(world, doors);
    terminals(world, doors);
    for (var room : List.of("lobby", "den", "hall", "s-ada", "b-room", "attic")) {
      doors.add(
          new Door(
              "report a room session in " + room,
              ops -> ops.recordRoomConversation(room, "claude-code", "session-1", null, null),
              actor -> actor.lane() == Actor.Lane.CLI || actor.actingFde() == null));
    }
    for (var project : List.of("acme", "beta")) {
      doors.add(
          new Door(
              "create room r-new in " + project,
              ops ->
                  ops.createRoom(
                      RoomCreateRequest.fromMap(
                          Map.of("id", "r-new", "project", project, "title", "t")),
                      Cast.OWNER)));
      doors.add(
          new Door(
              "create room r-new in " + project + " with an agent seated",
              ops ->
                  ops.createRoom(
                      RoomCreateRequest.fromMap(
                          Map.of(
                              "id",
                              "r-new",
                              "project",
                              project,
                              "title",
                              "t",
                              "member",
                              Map.of("agent", "claude-code"))),
                      Cast.OWNER)));
      for (var handle : BOXES) {
        doors.add(
            new Door(
                "ensure the home room of " + handle + " in " + project,
                ops ->
                    HomeRoom.ensure(
                        ops,
                        TestDefinitions.yaml(
                            "name: " + project + "\nagent:\n  type: claude-code\n"),
                        handle),
                actor -> actor.scope().admits(project)));
      }
    }
  }

  /**
   * Seating and unseating the agent of a spec born in another room, on each box: the world's own
   * {@code s-lobby} and {@code s-den}, unassigned, and one assigned to the box's FDE born in a room
   * of each standing — ada's {@code lobby}, bob's {@code den}, the deleted {@code attic}, and a
   * {@code ghost} this box never held — seeded inside the rehearsal, so the box is left as it was.
   */
  private static void seatings(World world, List<Door> doors) {
    for (var box : BOXES) {
      for (var spec : List.of("s-lobby", "s-den")) {
        seating(doors, spec, box, () -> {});
      }
      for (var room : List.of("lobby", "den", "attic", "ghost")) {
        var spec = box + "-born-in-" + room;
        seating(doors, spec, box, () -> bornIn(world, spec, room, box));
      }
    }
  }

  private static void seating(List<Door> doors, String spec, String box, Runnable seed) {
    doors.add(
        new Door(
            "seat an agent in " + spec + " on " + box + "'s box",
            ops -> {
              seed.run();
              return ops.addRoomMember(
                  spec, EngageRequest.fromMap(Map.of("agent", "claude-code")), box);
            }));
    doors.add(
        new Door(
            "unseat the agent of " + spec + " on " + box + "'s box",
            ops -> {
              seed.run();
              return ops.removeRoomMember(spec, box);
            }));
  }

  /** Spec {@code id}, assigned to and created by {@code fde}, born in {@code room}. */
  private static void bornIn(World world, String id, String room, String fde) {
    Acting.system(
        () ->
            world.box.specs.create(
                new SpecStore.SpecRow(
                        id,
                        "acme",
                        "Born in " + room,
                        SpecStatus.PENDING,
                        fde,
                        null,
                        null,
                        null,
                        null,
                        0,
                        fde,
                        null,
                        null,
                        null,
                        List.of(),
                        List.of())
                    .withRoomId(room)));
  }

  /**
   * A conflict parked on {@code type} {@code id}, seeded inside the rehearsal: this box's version
   * as it holds it, and a version of main's that differs, as a round would park it.
   */
  private static void parkConflict(World world, String type, String id) {
    Acting.system(
        () -> {
          var local = world.store(type).comparableSnapshot(id);
          var remote = new LinkedHashMap<>(local);
          remote.put("_rev", "9-main");
          new SyncConflicts(world.db)
              .record(
                  type,
                  id,
                  null,
                  YamlUtil.dumpJson(local),
                  YamlUtil.dumpJson(remote),
                  "9-main",
                  "main",
                  List.of());
        });
  }

  /** A login session of FDE {@code fde}'s, as the gateway mints one for the pty host. */
  /**
   * A live credential for run {@code run}, as a run's agent presents one, in place of the one its
   * dispatch minted, which no one here holds: asked last, after every door that reads the run.
   */
  private static String runCredential(World world, String run) {
    var credential = Secrets.mint("sailrun");
    world.db.execute("DELETE FROM run_credentials WHERE run_id = ?", run);
    world.db.execute(
        "INSERT INTO run_credentials (run_id, credential_hash, created_at, expires_at)"
            + " VALUES (?, ?, ?, ?)",
        run,
        Secrets.hash(credential),
        DateTimeUtils.now(),
        null);
    return credential;
  }

  private static String session(World world, String fde) {
    return new AuthSessionStore(world.db)
        .create(new FdeStore(world.db).byHandle(fde).orElseThrow().id(), Duration.ofHours(1))
        .token();
  }

  /**
   * Pinning a terminal session to a room ({@link HostAccess#admit}) as each FDE of the roster, on
   * main, where this box's own FDE is its operator, and on a node, where every FDE has the roster's
   * role: each FDE is the principal the pty host resolves from a session token of theirs, so the
   * door is asked once for each, by the box's operator.
   */
  private static void terminals(World world, List<Door> doors) {
    var configs =
        Map.of(
            "main",
            new SyncConfig(SyncConfig.ROLE_MAIN, null, Cast.OWNER),
            "a node",
            new SyncConfig("node", "sail@main", Cast.OWNER, "ada-box"));
    for (var box : configs.entrySet()) {
      var host = new HostAccess(world.db, new RoleRule(box::getValue, new FdeStore(world.db)));
      for (var fde :
          List.of(Cast.OWNER, Cast.OTHER, Cast.ADMIN, World.VIEWER_FDE, World.SCOPED_FDE)) {
        for (var room : List.of("lobby", "den", "hall", "s-ada", "b-room", "attic")) {
          var project = "b-room".equals(room) ? "beta" : "acme";
          doors.add(
              new Door(
                  "fde " + fde + " pins a terminal to " + room + " on " + box.getKey(),
                  ops -> {
                    host.admit(room, project, host.identity(session(world, fde)));
                    return "admitted";
                  },
                  AccessDoorsBaselineTest::operator));
        }
      }
      for (var fde : List.of(Cast.OWNER, World.VIEWER_FDE)) {
        doors.add(
            new Door(
                "fde " + fde + " pins a terminal to lobby under beta on " + box.getKey(),
                ops -> {
                  host.admit("lobby", "beta", host.identity(session(world, fde)));
                  return "admitted";
                },
                AccessDoorsBaselineTest::operator));
      }
    }
  }

  /** Whether {@code actor} is the box's operator, who asks a door that binds its own FDE. */
  private static boolean operator(Actor actor) {
    return actor.lane() == Actor.Lane.CLI && actor.role() == Role.ADMIN;
  }

  private static void projects(List<Door> doors) {
    for (var project : List.of("acme", "beta", "delta", "omega")) {
      doors.add(
          new Door(
              "change the definition of " + project,
              ops -> ops.writeProjectSection(project, "description", "changed", null)));
      doors.add(
          new Door(
              "serve the stack of " + project,
              ops -> ops.stack().serve(project, Duration.ofSeconds(1))));
      doors.add(new Door("stop the stack of " + project, ops -> ops.stack().stop(project)));
      doors.add(new Door("read the ports of " + project, ops -> ops.stack().ports(project)));
      doors.add(new Door("list the workspaces of " + project, ops -> ops.workspaces(project)));
      for (var box : BOXES) {
        doors.add(
            new Door(
                "restore a snapshot of " + project + " on " + box + "'s box",
                ops -> ops.restoreSnapshot(project, "snap", box)));
      }
      doors.add(
          new Door("delete a snapshot of " + project, ops -> ops.deleteSnapshot(project, "snap")));
    }
  }

  /** What an event names: the project it is filed under, its spec, and its data. */
  private record About(String label, String project, String spec, Map<String, Object> data) {}

  private static void events(World world, List<Door> doors) {
    var abouts =
        List.of(
            new About("spec s-ada", "acme", "s-ada", Map.of()),
            new About("spec s-bob", "acme", "s-bob", Map.of()),
            new About("spec s-beta", "beta", "s-beta", Map.of()),
            new About("spec ghost", "acme", "ghost", Map.of()),
            new About("ada's run", "acme", null, Map.of("run_id", Cast.ADA_RUN)),
            new About("bob's run", "acme", null, Map.of("run_id", Cast.BOB_RUN)),
            new About("ada's run of s-bob", "acme", null, Map.of("run_id", World.HANDED_OVER_RUN)),
            new About("ada's beta run", "beta", null, Map.of("run_id", World.BETA_RUN)),
            new About(
                "a message in lobby",
                "acme",
                "lobby",
                Map.of("message_id", world.id("msg(lobby by ada)"))),
            new About(
                "a message in b-room",
                "beta",
                "b-room",
                Map.of("message_id", world.id("msg(b-room by ada)"))));
    for (var type :
        List.of(
            "agent_session_started",
            "agent_session_stopped",
            "review_completed",
            "spec_message_posted",
            "board_updated",
            "spec_created")) {
      for (var about : abouts) {
        for (var retold : List.of(false, true)) {
          doors.add(
              new Door(
                  "publish " + type + " about " + about.label() + (retold ? " retold" : ""),
                  ops -> ops.publishEvent(event(type, about, retold))));
        }
      }
    }
  }

  private static Event event(String type, About about, boolean retold) {
    var data = new LinkedHashMap<String, Object>(about.data());
    if (retold) {
      data.put("source", "sync");
    }
    var event = new LinkedHashMap<String, Object>();
    event.put("ts", "2026-11-10T00:00:00Z");
    event.put("project", about.project());
    if (about.spec() != null) {
      event.put("spec", about.spec());
    }
    event.put("type", type);
    event.put("agent", "claude-code");
    event.put("host", "box");
    event.put("data", data);
    return Event.fromMap(event);
  }

  private static SpecCreateRequest created(String id, String project, String room) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", id);
    map.put("project", project);
    map.put("title", id);
    map.put("room_id", room);
    return SpecCreateRequest.fromMap(map);
  }

  private static SpecUpdateRequest updated(Map<String, Object> fields) {
    return SpecUpdateRequest.fromMap(fields);
  }

  /**
   * The dispatch admission a build dispatch and a room's seating ask of a spec on {@code box},
   * asked directly, since a dispatch through the operations first needs a running container: every
   * dispatch reads its spec in the caller's scope first.
   */
  private static Object dispatchAdmission(World world, String spec, String box) {
    LaunchAdmission.requireAllowed(world.box.specs.findById(spec).orElseThrow().toSpec(), box);
    return "admitted";
  }

  /** What {@code door} answers the bound actor, as one line. */
  private static String answer(Door door, SailOperations operations) {
    try {
      return switch (door.ask().ask(operations)) {
        case Result.Success<?> success -> "ok " + shown(success.value());
        case Result.Failure<?> failure ->
            Corpus.denied(
                code(failure.errorCode()), failure.fullError() + cause(failure), failure.remedy());
        case Object value -> "ok " + shown(value);
      };
    } catch (ApiException refused) {
      return Corpus.denied(
          code(refused.failure().errorCode()), refused.failure().fullError(), refused.remedy());
    } catch (IOException refused) {
      return Corpus.refused(refused);
    } catch (RuntimeException failed) {
      if (failed instanceof Remedied) {
        return Corpus.refused(failed);
      }
      throw failed;
    } catch (Exception failed) {
      throw new IllegalStateException(door.label() + " failed other than by a refusal", failed);
    }
  }

  /** What an internal failure was caused by, which its message does not say; empty otherwise. */
  private static String cause(Result.Failure<?> failure) {
    return failure.errorCode() == ErrorCode.INTERNAL && failure.cause() != null
        ? " ("
            + failure.cause().getClass().getSimpleName()
            + ": "
            + failure.cause().getMessage()
            + ")"
        : "";
  }

  private static String code(ErrorCode code) {
    return code.name() + " " + code.httpCode();
  }

  /**
   * {@code value}'s type and every id it shows, sorted: who sees what is the door's answer, while a
   * list's order follows when its rows last moved, which a fixture written within one millisecond
   * leaves to chance. A list is a list, whatever class holds it, and a home room's outcome is shown
   * whole.
   */
  private static String shown(Object value) {
    if (value instanceof HomeRoom.Outcome outcome) {
      return "Outcome " + outcome.toMap();
    }
    if (value instanceof String said) {
      return said;
    }
    var ids = new ArrayList<String>();
    collect(value instanceof Mappable mappable ? mappable.toMap() : value, ids);
    ids.sort(null);
    var type = value instanceof List<?> ? "List" : value.getClass().getSimpleName();
    return type + (ids.isEmpty() ? "" : " " + String.join(", ", ids));
  }

  private static void collect(Object value, List<String> ids) {
    switch (value) {
      case Mappable mappable -> collect(mappable.toMap(), ids);
      case Map<?, ?> map ->
          map.forEach(
              (key, field) -> {
                if (Set.of("id", "name").contains(key) && field instanceof String id) {
                  ids.add(id);
                } else {
                  collect(field, ids);
                }
              });
      case List<?> list -> list.forEach(item -> collect(item, ids));
      case null, default -> {}
    }
  }
}
