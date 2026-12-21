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
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.HostToken;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.WorkspaceOwner;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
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
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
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
 * Snapshot of every access decision at the API and terminal doors ({@link Baseline}, {@code
 * infra-doors}).
 */
@Timeout(value = 600, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class AccessDoorsBaselineTest {

  private static final Set<Actor.Lane> DOOR_LANES = Set.of(Actor.Lane.CLI, Actor.Lane.API);

  @TempDir Path tempDir;

  private record Door(String label, Ask ask, Predicate<Actor> reaches) {

    Door(String label, Ask ask) {
      this(label, ask, actor -> true);
    }
  }

  @FunctionalInterface
  private interface Ask {
    Object ask(SailOperations operations) throws Exception;
  }

  @Test
  void everyDoorAnswersAsTheBaselineRecords() throws IOException {
    try (var world = new World();
        var operations =
            TestControlPlane.standalone(
                OperationsFactory.create(
                    world.db,
                    workspacesOfAcme(world, new ScriptedShellExecutor())
                        .onOk("incus list", "[]")
                        .onOk("incus storage list", "[{\"name\": \"tank\", \"driver\": \"zfs\"}]"),
                    SessionYield.NONE),
                world.db,
                tempDir)) {
      var corpus = new Corpus(world.minted());
      var doors = doors();
      var printed =
          stderrOf(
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
      assertEquals(List.of(), printed.lines().toList(), "a door prints nothing");
      channelDoors(world, tickets(world, corpus), corpus);
      Baseline.check("infra-doors", corpus);
    }
  }

  private static String stderrOf(Runnable work) {
    var previous = System.err;
    var captured = new java.io.ByteArrayOutputStream();
    System.setErr(new java.io.PrintStream(captured, true, java.nio.charset.StandardCharsets.UTF_8));
    try {
      work.run();
      return captured.toString(java.nio.charset.StandardCharsets.UTF_8);
    } finally {
      System.setErr(previous);
    }
  }

  private static ScriptedShellExecutor workspacesOfAcme(World world, ScriptedShellExecutor incus) {
    return workspacesOfAcme(world, incus, List.of());
  }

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
        .onOk("incus config device show acme-", "")
        .onOk("incus config device add acme-", "")
        .onOk("incus config device remove acme-", "")
        .onOk("incus file push", "")
        .onOk("incus exec acme-", "")
        .onOk("incus stop acme-", "")
        .onOk("incus delete acme-", "")
        .onOk("incus list --format json", "[" + String.join(",", all) + "]");
  }

  private static final Map<String, String> WORKSPACES =
      Map.of("try", Cast.OWNER, "spare", Cast.OTHER, "loose", "");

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

  private static List<Door> doors() {
    var doors = new ArrayList<Door>();
    reads(doors);
    projects(doors);
    workspaceDoors(doors);
    logins(doors);
    passkeys(doors);
    preferences(doors);
    return doors;
  }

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

  private Seated tickets(World world, Corpus corpus) throws IOException {
    var roles = new RoleRule(() -> Cast.OWNER, new FdeStore(world.db));
    var seated = seatThreadComputer(world);
    var incus =
        workspacesOfAcme(world, threadComputerOf(world, seated, new ScriptedShellExecutor()));
    var pty =
        new HostLanes.Pty(
            world.db,
            roles,
            new BoxInstances(new ScriptedShellExecutor()),
            TestWorkspaces.over(incus),
            project ->
                Optional.of(
                    TestDefinitions.yaml(
                        "name: "
                            + project
                            + "\nagent:\n  type: claude-code\n  install: [claude-code]\n")),
            handle ->
                WorkspaceOwner.of(new FdeStore(world.db), handle, Cast.OWNER, Optional.empty()),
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
                throw new IOException("Rooms have been removed.");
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
              public Optional<ai.singlr.sail.store.LoginStore.Login> agent(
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

  private record Seated(
      String channel, String thread, String computer, String bare, String leftThread) {}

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
    var roles = new RoleRule(() -> Cast.OWNER, new FdeStore(world.db));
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
                      () ->
                          "ok begun "
                              + starts.start(person, seated.bare(), null).value().begun())));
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
    var titles = new TerminalSessionTitleStore(world.db, log, InstantSource.system());
    var holdingTurns = new HoldingTurns(turns);
    var threads =
        new ThreadComputers(
            new ComputerStore(world.db, log, InstantSource.system()),
            titles,
            new FdeStore(world.db),
            Optional.of(door),
            new RemoteThreadTerminals(stores.runners(), Optional.empty(), titles, holdingTurns),
            holdingTurns);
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

  private static void reads(List<Door> doors) {
    doors.add(new Door("list projects", Operations::projects));
    for (var project : List.of("acme", "beta", "omega")) {
      doors.add(new Door("read project " + project, ops -> ops.project(project)));
      doors.add(new Door("read definition of " + project, ops -> ops.projectDefinition(project)));
      doors.add(new Door("list files of " + project, ops -> ops.projectFiles(project).list()));
    }
  }

  private static String session(World world, String fde) {
    return new AuthSessionStore(world.db)
        .create(new FdeStore(world.db).byHandle(fde).orElseThrow().id(), Duration.ofHours(1))
        .token();
  }

  private static void projects(List<Door> doors) {
    for (var project : List.of("acme", "beta", "delta", "omega")) {
      doors.add(
          new Door(
              "change the definition of " + project,
              ops -> ops.writeProjectSection(project, "description", "changed", null)));
      doors.add(new Door("list the workspaces of " + project, ops -> ops.workspaces(project)));
    }
  }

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

  private static String shown(Object value) {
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
