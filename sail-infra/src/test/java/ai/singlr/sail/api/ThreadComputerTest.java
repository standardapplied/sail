/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.line;
import static ai.singlr.sail.api.ChatBench.over;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import java.net.InetSocketAddress;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * A thread's computer (MODEL.md, threads rule 6; V5): the thread's own workspace, made as its owner
 * when its agent's first turn needs it and told by {@code computer.changed} to everyone who sees
 * the thread; or, for a thread bound before V5, the owner's workspace it shares while it is theirs.
 */
class ThreadComputerTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final Map<String, Object> NONE = Map.of("kind", "none", "state", "none");

  @TempDir Path dir;
  private ThreadBench bench;

  @BeforeEach
  void setUp() {
    bench = new ThreadBench(dir);
  }

  @AfterEach
  void tearDown() {
    bench.close();
  }

  /**
   * Before a turn a thread has no computer; its agent's first turn asks for one, made as the owner
   * off the request, said starting then running by {@code computer.changed}, the same bytes to the
   * owner and to another member, and the turn runs in it; every read of the thread says it.
   */
  @Test
  void theFirstTurnMakesTheThreadsOwnComputerToldToEveryoneWhoSeesIt() {
    var sam = bench.openStream(bench.samId);
    var tom = bench.openStream(bench.tomId);
    var plain =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-plain", "Plain", "No agent", List.of());
    bench.executor.quiesce();
    assertEquals(NONE, computerOf(bench.samId, plain.id()));

    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-c1",
            "Build",
            "Run the build",
            List.of("claude-code"));
    bench.executor.quiesce();

    var name = ThreadBench.computerOf(thread.id());
    var since = DateTimeUtils.format(DateTimeUtils.now());
    var starting = Map.of("kind", "workspace", "state", "starting", "since", since);
    var running =
        Map.of("kind", "workspace", "state", "running", "template_version", "v1", "since", since);
    assertEquals(List.of(starting, running), changedComputers(bench.drain(sam), thread.id()));
    assertEquals(List.of(starting, running), changedComputers(bench.drain(tom), thread.id()));
    assertEquals(running, computerOf(bench.tomId, thread.id()));
    assertEquals("acme-" + name, bench.chat.processes.starts.getLast().container());
    assertEquals(
        List.of(
            new FakeComputers.BroughtUp(
                new ComputerMaker.Place("acme", name), thread.id(), false, "sam")),
        bench.computers.broughtUp,
        "made once, as its owner");
    assertEquals(
        new ThreadStore.Computer(
            "acme",
            name,
            ComputerStore.State.RUNNING,
            "v1",
            DateTimeUtils.now(),
            false,
            null,
            null,
            null,
            null,
            0,
            false),
        bench
            .stores
            .threads()
            .threads(bench.tomId, bench.acmeChannel.id(), null, null)
            .value()
            .threads()
            .stream()
            .filter(listed -> listed.id().equals(thread.id()))
            .findFirst()
            .orElseThrow()
            .computer());
    assertEquals(NONE, computerOf(bench.samId, plain.id()));
  }

  /**
   * A thread bound before V5 shares its owner's workspace while it is theirs (rule 9): its turns
   * run there, nothing is made, and its computer stays the shared one.
   */
  @Test
  void aThreadBoundBeforeKeepsSharingItsOwnersWorkspaceWhileItIsTheirs() {
    var thread =
        bench.createSharedThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-c2",
            "Keep",
            "First",
            List.of("claude-code"),
            "try");
    bench.executor.quiesce();

    assertEquals("acme-try", bench.chat.processes.starts.getLast().container());
    again(thread.id(), "msg-c2-again", "Again");

    assertEquals(2, bench.chat.processes.starts.size());
    assertEquals("acme-try", bench.chat.processes.starts.getLast().container());
    assertEquals(List.of(), bench.computers.broughtUp);
    var computer = threadOf(thread.id()).computer();
    assertTrue(computer.shared());
    assertEquals("try", computer.workspace());
  }

  /**
   * A restricted thread's computer is told to its participants alone: a member who does not take
   * part hears nothing of it and cannot read it.
   */
  @Test
  void aRestrictedThreadsComputerIsToldToItsParticipantsAlone() {
    var sam = bench.openStream(bench.samId);
    var tom = bench.openStream(bench.tomId);
    var created =
        bench
            .stores
            .threads()
            .createThread(
                bench.samId,
                bench.acmeChannel.id(),
                "th-c3",
                "Private",
                "Just mine",
                ThreadStore.Visibility.RESTRICTED,
                List.of("claude-code"));
    var threadId = created.value().id();
    bench.turns.posted(threadId, bench.samId, false);
    bench.executor.quiesce();

    assertEquals(2, changedComputers(bench.drain(sam), threadId).size());
    assertEquals(List.of(), changedComputers(bench.drain(tom), threadId));
    assertThrows(
        MessagingNotFoundException.class,
        () -> bench.stores.threads().thread(bench.tomId, threadId));
  }

  /**
   * Which workspace a thread's computer is, its owner alone is told: everyone who reads the thread
   * (a member whose credential is scoped away from the channel's project too, as the channels'
   * routes read by membership) reads only that it has one, and its route refuses them in words.
   */
  @Test
  void onlyTheOwnerIsToldWhichWorkspaceTheThreadsComputerIs() throws Exception {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-c4",
            "Scoped",
            "Run it",
            List.of("claude-code"));
    bench.executor.quiesce();
    var plain =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-c5", "Plain", "No agent", List.of());
    bench.chat.fdes.restrict("tom");
    bench.chat.fdes.grant("tom", "beta");
    try (var http = new ThreadHttp(bench)) {
      var read = http.send("GET", "/v1/threads/" + thread.id(), http.tokenFor("tom"), null);
      var toms = http.send("GET", computer(thread.id()), http.tokenFor("tom"), null);
      var sams = http.send("GET", computer(thread.id()), http.tokenFor("sam"), null);
      var none = http.send("GET", computer(plain.id()), http.tokenFor("sam"), null);
      var ticket =
          http.send(
              "POST",
              "/v1/threads/" + thread.id() + "/terminal:ticket",
              http.tokenFor("tom"),
              Map.of());

      var since = DateTimeUtils.format(DateTimeUtils.now());
      assertEquals(
          Map.of("kind", "workspace", "state", "running", "template_version", "v1", "since", since),
          YamlUtil.parseMap(read.body()).get("computer"));
      assertEquals(403, toms.statusCode());
      assertEquals(
          "Only the thread's owner opens its Terminal and Files.", errorOf(toms).get("message"));
      assertEquals(
          Map.of(
              "schema_version",
              1,
              "kind",
              "workspace",
              "state",
              "running",
              "template_version",
              "v1",
              "since",
              since,
              "project",
              "acme",
              "workspace",
              ThreadBench.computerOf(thread.id())),
          YamlUtil.parseMap(sams.body()));
      assertEquals(
          Optional.of(Long.toString(bench.stores.streamLog().position())),
          sams.headers().firstValue("Seq"));
      assertEquals(409, none.statusCode());
      assertEquals(
          "This thread has no computer yet: Start computer creates one.",
          errorOf(none).get("message"));
      assertEquals(403, ticket.statusCode());
      var path = "/v1/threads/" + thread.id() + "/terminal:ticket";
      var sam = http.tokenFor("sam");
      assertEquals(
          List.of(
              "open must be true or false.",
              "A terminal ticket attaches to a session or opens one, not both."),
          List.of(
              errorOf(http.send("POST", path, sam, Map.of("open", "yes"))).get("message"),
              errorOf(http.send("POST", path, sam, Map.of("session", "app-shell", "open", true)))
                  .get("message")));
      assertEquals(
          "This runner offers no terminal over the network; ask an admin.",
          errorOf(http.send("POST", path, sam, Map.of("open", true))).get("message"));
      assertEquals(422, http.send("POST", path, sam, Map.of("workspace", "try")).statusCode());
      assertEquals(
          "This runner offers no terminal over the network; ask an admin.",
          errorOf(http.send("POST", path, sam, Map.of("session", "app-shell"))).get("message"),
          "a session named as a session may be is asked of the door");
      var unnamed = http.send("POST", path, sam, Map.of("session", "../x"));
      assertEquals(422, unnamed.statusCode());
      assertTrue(
          errorOf(unnamed).get("message").toString().startsWith("Invalid session name"),
          unnamed.body());

      var name = ThreadBench.computerOf(thread.id());
      bench.chat.incus.onOk(
          "incus list --format json",
          "["
              + ChatBench.workspace(name, "tom", bench.chat.fdes.byHandle("tom").orElseThrow().id())
              + "]");
      var gone = http.send("GET", computer(thread.id()), sam, null);
      var goneTicket = http.send("POST", path, sam, Map.of());
      assertEquals(List.of(409, 409), List.of(gone.statusCode(), goneTicket.statusCode()));
      assertEquals(
          List.of(
              "This thread's computer is gone: Start computer creates another.",
              "This thread's computer is gone: Start computer creates another."),
          List.of(errorOf(gone).get("message"), errorOf(goneTicket).get("message")));
      assertFalse(gone.body().contains(name), "another person's workspace is never named");
      assertFalse(
          MessagingRouter.Turns.none(bench.stores).holds(bench.samId, "acme", "try", null),
          "a server with no turns holds no thread's computer");
    }
  }

  /**
   * A thread's terminal ticket is chosen by the server: the owner's own newest live shell in the
   * computer with no client attached, never an agent's session, another person's or one attached
   * elsewhere; a new shell when there is none, or when asked to open one; the session the client
   * holds when it names one, refused when it is not the owner's live shell there.
   */
  @Test
  void theServerChoosesTheThreadsTerminalSession() {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-c6", "Choose", "Go", List.of("claude-code"));
    bench.executor.quiesce();
    var asked = new ArrayList<String>();
    var listed = new AtomicReference<List<PtyMessage.SessionInfo>>(List.of());
    var door =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                asked.add(action.wire() + " " + target + " " + workspace);
                return new PtyMessage.Ticket("t-" + asked.size());
              }

              @Override
              public PtyMessage sessions(String credential) {
                return new PtyMessage.Sessions(listed.get(), null);
              }
            },
            new InetSocketAddress("127.0.0.1", 7900));
    var titles =
        new TerminalSessionTitleStore(
            bench.stores.db(), bench.stores.streamLog(), bench.stores.clock());
    var computers =
        new ThreadComputers(
            bench.stores.computers(),
            titles,
            bench.chat.fdes,
            Optional.of(door),
            new RemoteThreadTerminals(
                bench.stores.runners(), Optional.empty(), titles, bench.turns),
            bench.turns);
    var name = ThreadBench.computerOf(thread.id());
    var agent = new PtyMessage.Agent("claude-code", "default", false, false);
    var signIn = new PtyMessage.Agent("claude-code", "default", false, true);
    listed.set(
        List.of(
            session("app-signin", "sam", 0, signIn, 6, name),
            session("app-agent", "sam", 0, agent, 5, name),
            session("app-held", "sam", 1, null, 4, name),
            session("app-toms", "tom", 0, null, 3, name),
            session("app-shell", "sam", 0, null, 2, name),
            session("app-older", "sam", 0, null, 1, name)));

    var chosen = computers.terminal(bench.samId, "tok", thread.id(), null, false);
    var held = computers.terminal(bench.samId, "tok", thread.id(), "app-held", false);
    var opened = computers.terminal(bench.samId, "tok", thread.id(), null, true);
    listed.set(
        List.of(
            session("app-signin", "sam", 0, signIn, 6, name),
            session("app-agent", "sam", 0, agent, 5, name),
            session("app-toms", "tom", 0, null, 3, name)));
    var fresh = computers.terminal(bench.samId, "tok", thread.id(), null, false);
    var agentTicket = computers.terminal(bench.samId, "tok", thread.id(), "app-agent", false);
    var gone =
        assertThrows(
            MessagingNotFoundException.class,
            () -> computers.terminal(bench.samId, "tok", thread.id(), "app-gone", false));
    var signInRefused =
        assertThrows(
            MessagingNotFoundException.class,
            () -> computers.terminal(bench.samId, "tok", thread.id(), "app-signin", false));
    var tomsNamed =
        assertThrows(
            MessagingNotFoundException.class,
            () -> computers.terminal(bench.samId, "tok", thread.id(), "app-toms", false));
    var toms =
        assertThrows(
            MessagingRefusedException.class,
            () -> computers.terminal(bench.tomId, "tok", thread.id(), null, false));

    assertEquals(
        List.of("app-shell", "attach"),
        List.of(chosen.session().orElseThrow().name(), chosen.toMap().get("start")));
    assertEquals("app-held", held.session().orElseThrow().name());
    assertEquals(
        List.of(true, true),
        List.of(opened.session().orElseThrow().opens(), fresh.session().orElseThrow().opens()));
    assertEquals(
        List.of("app-agent", "attach"),
        List.of(agentTicket.session().orElseThrow().name(), agentTicket.toMap().get("start")),
        "explicit session attaches to an owner's live agent session");
    assertEquals(Map.of("project", "acme", "workspace", name), opened.toMap().get("place"));
    assertEquals(
        List.of(
            "attach app-shell ",
            "attach app-held ",
            "open acme " + name,
            "open acme " + name,
            "attach app-agent "),
        asked);
    assertEquals(
        "No live session 'app-gone' of yours in this thread's computer.", gone.getMessage());
    assertEquals(
        "No live session 'app-signin' of yours in this thread's computer.",
        signInRefused.getMessage(),
        "a harness sign-in prompt is never a terminal to attach");
    assertEquals(
        "No live session 'app-toms' of yours in this thread's computer.", tomsNamed.getMessage());
    assertEquals("Only the thread's owner opens its Terminal and Files.", toms.getMessage());
  }

  /**
   * {@code GET /v1/threads/{t}/terminal/sessions} lists the owner's live attachable sessions on
   * that thread's running computer, agent sessions included, newest first; non-running states
   * answer an empty list beside the computer's state rather than a refusal; non-owners are refused.
   */
  @Test
  void threadTerminalSessionsListsOwnersLiveAgentAndShellSessionsAndNonRunningStates()
      throws Exception {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-ts1", "Live", "Go", List.of("claude-code"));
    var plain =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-ts2", "Plain", "No box", List.of());
    bench.executor.quiesce();
    var listed = new AtomicReference<List<PtyMessage.SessionInfo>>(List.of());
    var door =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                return new PtyMessage.Ticket("t-1");
              }

              @Override
              public PtyMessage sessions(String credential) {
                return new PtyMessage.Sessions(listed.get(), null);
              }
            },
            new InetSocketAddress("127.0.0.1", 7900));
    var titles =
        new TerminalSessionTitleStore(
            bench.stores.db(), bench.stores.streamLog(), bench.stores.clock());
    var computers =
        new ThreadComputers(
            bench.stores.computers(),
            titles,
            bench.chat.fdes,
            Optional.of(door),
            new RemoteThreadTerminals(
                bench.stores.runners(), Optional.empty(), titles, bench.turns),
            bench.turns);
    var name = ThreadBench.computerOf(thread.id());
    var claude = new PtyMessage.Agent("claude-code", "default", true, false);
    var signIn = new PtyMessage.Agent("claude-code", "default", true, true);
    var dead =
        new PtyMessage.SessionInfo(
            "app-dead",
            "i-dead",
            false,
            0,
            "",
            "",
            List.of("bash", "-l"),
            "acme",
            name,
            "sam",
            9_000L,
            "exited",
            PtyMessage.Agent.NONE);
    listed.set(
        List.of(
            dead,
            session("app-signin", "sam", 0, signIn, 8_000L, name),
            session("app-shell", "sam", 1, null, 2_000L, name),
            session("app-claude", "sam", 0, claude, 5_000L, name),
            session("app-toms", "tom", 0, null, 7_000L, name)));

    var running = computers.terminalSessions(bench.samId, "tok", thread.id());
    assertEquals(Map.of("state", "running"), running.value().get("computer"));
    @SuppressWarnings("unchecked")
    var sessions = (List<Map<String, Object>>) running.value().get("sessions");
    assertEquals(2, sessions.size());
    assertEquals("app-claude", sessions.get(0).get("name"));
    assertEquals("sam", sessions.get(0).get("opener"));
    assertEquals(0, sessions.get(0).get("attached"));
    assertEquals(
        DateTimeUtils.format(DateTimeUtils.ofMillis(5_000L)), sessions.get(0).get("created_at"));
    assertEquals(List.of("bash", "-l"), sessions.get(0).get("command"));
    assertEquals(
        Map.of(
            "harness",
            "claude-code",
            "display",
            "Claude Code",
            "mode",
            "default",
            "login",
            "inside",
            "sign_in",
            false),
        sessions.get(0).get("agent"));
    assertEquals("app-shell", sessions.get(1).get("name"));
    assertEquals(1, sessions.get(1).get("attached"));
    assertEquals(null, sessions.get(1).get("agent"));

    var none = computers.terminalSessions(bench.samId, "tok", plain.id());
    assertEquals(Map.of("state", "none"), none.value().get("computer"));
    assertEquals(List.of(), none.value().get("sessions"));

    bench.chat.db.execute(
        "UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", thread.id());
    var stopped = computers.terminalSessions(bench.samId, "tok", thread.id());
    assertEquals(Map.of("state", "stopped"), stopped.value().get("computer"));
    assertEquals(List.of(), stopped.value().get("sessions"));

    bench.chat.db.execute(
        "UPDATE thread_computers SET state = 'running' WHERE thread_id = ?1", thread.id());
    bench.chat.incus.onOk("incus list --format json", "[]");
    var gone = computers.terminalSessions(bench.samId, "tok", thread.id());
    assertEquals(Map.of("state", "gone"), gone.value().get("computer"));
    assertEquals(List.of(), gone.value().get("sessions"));

    assertThrows(
        MessagingRefusedException.class,
        () -> computers.terminalSessions(bench.tomId, "tok", thread.id()));

    try (var http = new ThreadHttp(bench)) {
      var res =
          http.send(
              "GET",
              "/v1/threads/" + plain.id() + "/terminal/sessions",
              http.tokenFor("sam"),
              null);
      assertEquals(200, res.statusCode());
      assertEquals(
          Optional.of(Long.toString(bench.stores.streamLog().position())),
          res.headers().firstValue("Seq"));
      var parsed = YamlUtil.parseMap(res.body());
      assertEquals(Map.of("state", "none"), parsed.get("computer"));
      assertEquals(List.of(), parsed.get("sessions"));
      assertEquals(
          422,
          http.send(
                  "GET",
                  "/v1/threads/" + plain.id() + "/terminal/sessions?bad=1",
                  http.tokenFor("sam"),
                  null)
              .statusCode());
      assertEquals(
          403,
          http.send(
                  "GET",
                  "/v1/threads/" + plain.id() + "/terminal/sessions",
                  http.tokenFor("tom"),
                  null)
              .statusCode());
    }
  }

  /**
   * {@code PATCH /v1/threads/{t}/terminal/sessions/{session}} renames or clears a live attachable
   * session's display title for the thread's owner, reflects it on both {@code /terminal/sessions}
   * and {@code /v1/terminals} (omitting when unset), and enforces ownership, write-gate,
   * validation, computer state, and session liveness rules.
   */
  @Test
  void terminalSessionRenamePersistsSurfacesInListingsClearsAndEnforcesGuards() throws Exception {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-ren1", "Live", "Go", List.of("claude-code"));
    var plain =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-ren2", "Plain", "No box", List.of());
    bench.executor.quiesce();
    var ws = ThreadBench.computerOf(thread.id());
    var claude = new PtyMessage.Agent("claude-code", "default", true, false);
    var signIn = new PtyMessage.Agent("claude-code", "default", true, true);
    var listed =
        new AtomicReference<>(
            List.of(
                session("app-claude", "sam", 0, claude, 5_000L, ws),
                session("app-shell", "sam", 1, null, 2_000L, ws),
                session("app-signin", "sam", 0, signIn, 8_000L, ws),
                session("app-toms", "tom", 0, null, 7_000L, ws)));
    var door =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                return new PtyMessage.Ticket("t-1");
              }

              @Override
              public PtyMessage sessions(String credential) {
                return new PtyMessage.Sessions(listed.get(), null);
              }
            },
            new InetSocketAddress("127.0.0.1", 7900));
    var network = new SailApiServer.PrivateNetwork(Optional.empty(), Optional.of(door));
    var viewerToken =
        new TokenStore(bench.chat.db).create("tok-sam-ro", "viewer", bench.samId, null).token();

    try (var http = new ThreadHttp(bench, network)) {
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var path = "/v1/threads/" + thread.id() + "/terminal/sessions/app-claude";

      // Rename live agent session (with surrounding whitespace trimmed)
      var renamed = http.send("PATCH", path, sam, Map.of("title", "  API server  "));
      assertEquals(200, renamed.statusCode(), renamed.body());
      assertEquals(
          Optional.of(Long.toString(bench.stores.streamLog().position())),
          renamed.headers().firstValue("Seq"));
      assertEquals(
          Map.of("session", "app-claude", "title", "API server", "schema_version", 1),
          YamlUtil.parseMap(renamed.body()));

      // GET /v1/threads/{t}/terminal/sessions includes title on renamed session and omits on others
      var threadSessions =
          YamlUtil.parseMap(
              http.send("GET", "/v1/threads/" + thread.id() + "/terminal/sessions", sam, null)
                  .body());
      @SuppressWarnings("unchecked")
      var sessions = (List<Map<String, Object>>) threadSessions.get("sessions");
      assertEquals("API server", sessions.get(0).get("title"));
      assertFalse(sessions.get(1).containsKey("title"));

      // GET /v1/terminals also includes title on renamed session and omits on others
      var terminals = YamlUtil.parseMap(http.send("GET", "/v1/terminals", sam, null).body());
      @SuppressWarnings("unchecked")
      var entries = (List<Map<String, Object>>) terminals.get("terminals");
      assertEquals(1, entries.size());
      @SuppressWarnings("unchecked")
      var listedSessions = (List<Map<String, Object>>) entries.getFirst().get("sessions");
      assertEquals("API server", listedSessions.get(0).get("title"));
      assertFalse(listedSessions.get(1).containsKey("title"));

      // Validation & authorization refusals
      assertEquals(
          422, http.send("PATCH", path + "?extra=1", sam, Map.of("title", "X")).statusCode());
      assertEquals(422, http.send("PATCH", path, sam, Map.of()).statusCode());
      assertEquals(422, http.send("PATCH", path, sam, Map.of("other", "x")).statusCode());
      assertEquals(422, http.send("PATCH", path, sam, Map.of("title", 123)).statusCode());
      assertEquals(422, http.send("PATCH", path, sam, Map.of("title", "   ")).statusCode());
      assertEquals(422, http.send("PATCH", path, sam, Map.of("title", "Bad\nTitle")).statusCode());
      assertEquals(422, http.send("PATCH", path, sam, Map.of("title", "API\n")).statusCode());
      assertEquals(422, http.send("PATCH", path, sam, Map.of("title", "\tAPI")).statusCode());
      assertEquals(
          422,
          http.send(
                  "PATCH",
                  "/v1/threads/" + thread.id() + "/terminal/sessions/bad..name",
                  sam,
                  Map.of("title", "Ok"))
              .statusCode());
      assertEquals(403, http.send("PATCH", path, tom, Map.of("title", "Hijack")).statusCode());
      assertEquals(
          403, http.send("PATCH", path, viewerToken, Map.of("title", "ReadOnly")).statusCode());
      // Non-member (even admin) -> 404; admin member who is not owner -> 403
      var ada = http.tokenFor("ada");
      assertEquals(404, http.send("PATCH", path, ada, Map.of("title", "Outsider")).statusCode());
      bench.stores.channels().addMember(bench.samId, bench.acmeChannel.id(), bench.adaId);
      assertEquals(
          403, http.send("PATCH", path, ada, Map.of("title", "AdminNotOwner")).statusCode());

      // Non-live / sign-in / other-user session -> 404
      assertEquals(
          404,
          http.send(
                  "PATCH",
                  "/v1/threads/" + thread.id() + "/terminal/sessions/app-missing",
                  sam,
                  Map.of("title", "Ghost"))
              .statusCode());
      assertEquals(
          404,
          http.send(
                  "PATCH",
                  "/v1/threads/" + thread.id() + "/terminal/sessions/app-signin",
                  sam,
                  Map.of("title", "SignIn"))
              .statusCode());
      assertEquals(
          404,
          http.send(
                  "PATCH",
                  "/v1/threads/" + thread.id() + "/terminal/sessions/app-toms",
                  sam,
                  Map.of("title", "Toms"))
              .statusCode());

      // Without terminal door offered -> 404 (TERMINAL_NOT_OFFERED)
      var noDoorTitles =
          new TerminalSessionTitleStore(
              bench.stores.db(), bench.stores.streamLog(), bench.stores.clock());
      var noDoor =
          new ThreadComputers(
              bench.stores.computers(),
              noDoorTitles,
              bench.chat.fdes,
              Optional.empty(),
              new RemoteThreadTerminals(
                  bench.stores.runners(), Optional.empty(), noDoorTitles, bench.turns),
              bench.turns);
      var notOffered =
          assertThrows(
              ApiException.class,
              () ->
                  noDoor.renameTerminalSession(
                      bench.samId, "tok", thread.id(), "app-claude", "NoDoor"));
      assertEquals(ErrorCode.TERMINAL_NOT_OFFERED, notOffered.failure().errorCode());

      // Computer none -> 409 on set, 200 on clear (null)
      assertEquals(
          409,
          http.send(
                  "PATCH",
                  "/v1/threads/" + plain.id() + "/terminal/sessions/app-shell",
                  sam,
                  Map.of("title", "NoBox"))
              .statusCode());

      // Computer stopped -> 409 on set, 200 on clear (null)
      bench.chat.db.execute(
          "UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", thread.id());
      assertEquals(409, http.send("PATCH", path, sam, Map.of("title", "Stopped")).statusCode());
      var clearBody = new LinkedHashMap<String, Object>();
      clearBody.put("title", null);
      var cleared = http.send("PATCH", path, sam, clearBody);
      assertEquals(200, cleared.statusCode(), cleared.body());
      assertEquals(
          Map.of("session", "app-claude", "schema_version", 1), YamlUtil.parseMap(cleared.body()));
      assertEquals(
          Map.of(),
          new TerminalSessionTitleStore(
                  bench.stores.db(), bench.stores.streamLog(), bench.stores.clock())
              .titlesForThread(thread.id()));

      // Computer running in DB but gone from Incus -> 409 on set
      bench.chat.db.execute(
          "UPDATE thread_computers SET state = 'running' WHERE thread_id = ?1", thread.id());
      bench.chat.incus.onOk("incus list --format json", "[]");
      assertEquals(409, http.send("PATCH", path, sam, Map.of("title", "Gone")).statusCode());
    }
  }

  @Test
  void terminalSessionsChangedEmitsPersonOnlyOnRenameClearAndOpenNeverOnAttach() throws Exception {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "t-term-events",
            "Terminal events",
            "Go",
            List.of("claude-code"));
    bench.executor.quiesce();
    var ws = ThreadBench.computerOf(thread.id());
    var adminId =
        new ai.singlr.sail.store.FdeStore(bench.chat.db)
            .add("boss", "Boss", "boss@example.com", "admin")
            .id();
    var listed = List.of(session("app-shell", "sam", 0, null, 5_000L, ws));
    var door =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                return new PtyMessage.Ticket("t-1");
              }

              @Override
              public PtyMessage sessions(String credential) {
                return new PtyMessage.Sessions(listed, null);
              }
            },
            new InetSocketAddress("127.0.0.1", 7900));
    var network = new SailApiServer.PrivateNetwork(Optional.empty(), Optional.of(door));

    try (var http = new ThreadHttp(bench, network)) {
      var sam = http.tokenFor("sam");
      var path = "/v1/threads/" + thread.id() + "/terminal/sessions/app-shell";
      var ticketPath = "/v1/threads/" + thread.id() + "/terminal:ticket";

      // 1. Attach to existing idle shell -> NO terminal.sessions.changed event
      var beforeAttach = bench.stores.streamLog().position();
      var attached = http.send("POST", ticketPath, sam, null);
      assertEquals(201, attached.statusCode(), attached.body());
      assertEquals("attach", YamlUtil.parseMap(attached.body()).get("start"));
      assertEquals(beforeAttach, bench.stores.streamLog().position());

      // 2. Open a new session -> emits person-only terminal.sessions.changed
      var opened = http.send("POST", ticketPath, sam, Map.of("open", true));
      assertEquals(201, opened.statusCode(), opened.body());
      assertEquals("open", YamlUtil.parseMap(opened.body()).get("start"));
      var afterOpen = bench.stores.streamLog().position();
      assertEquals(beforeAttach + 1L, afterOpen);
      assertEquals(Optional.of(Long.toString(afterOpen)), opened.headers().firstValue("Seq"));
      var samOpenEvents = bench.stores.streamLog().page(bench.samId, beforeAttach, afterOpen);
      assertEquals(1, samOpenEvents.size());
      assertEquals(StreamLog.EventType.TERMINAL_SESSIONS_CHANGED, samOpenEvents.getFirst().type());
      assertEquals(
          Map.of("thread_id", thread.id()),
          YamlUtil.parseMap(samOpenEvents.getFirst().payload()).get("object"));
      assertEquals(List.of(), bench.stores.streamLog().page(bench.tomId, beforeAttach, afterOpen));
      assertEquals(List.of(), bench.stores.streamLog().page(adminId, beforeAttach, afterOpen));

      // 3. Rename emits person-only terminal.sessions.changed; no-op rename emits nothing
      var beforeRename = bench.stores.streamLog().position();
      assertEquals(200, http.send("PATCH", path, sam, Map.of("title", "Shell")).statusCode());
      var afterRename = bench.stores.streamLog().position();
      assertEquals(beforeRename + 1L, afterRename);
      assertEquals(1, bench.stores.streamLog().page(bench.samId, beforeRename, afterRename).size());
      assertEquals(List.of(), bench.stores.streamLog().page(adminId, beforeRename, afterRename));

      assertEquals(200, http.send("PATCH", path, sam, Map.of("title", "Shell")).statusCode());
      assertEquals(afterRename, bench.stores.streamLog().position());

      // 4. Clear emits person-only terminal.sessions.changed; second clear emits nothing
      var clearBody = new LinkedHashMap<String, Object>();
      clearBody.put("title", null);
      assertEquals(200, http.send("PATCH", path, sam, clearBody).statusCode());
      var afterClear = bench.stores.streamLog().position();
      assertEquals(afterRename + 1L, afterClear);
      assertEquals(200, http.send("PATCH", path, sam, clearBody).statusCode());
      assertEquals(afterClear, bench.stores.streamLog().position());
    }
  }

  private static PtyMessage.SessionInfo session(
      String name,
      String opener,
      int attached,
      PtyMessage.Agent agent,
      long created,
      String workspace) {
    return new PtyMessage.SessionInfo(
        name,
        "i-" + name,
        true,
        attached,
        "",
        "",
        List.of("bash", "-l"),
        "acme",
        workspace,
        opener,
        created,
        null,
        agent);
  }

  private static String computer(String threadId) {
    return "/v1/threads/" + threadId + "/computer";
  }

  private static Map<?, ?> errorOf(HttpResponse<String> answer) {
    return (Map<?, ?>) YamlUtil.parseMap(answer.body()).get("error");
  }

  /**
   * A shared workspace is held while it is the owner's, whole or still being made (no ready mark);
   * never another person's, nor a spec's workspace of theirs (its runs are operated by whoever
   * operates the spec's runs), nor one that is gone.
   */
  @Test
  void theHolderHoldsTheOwnersWorkspaceWholeOrBeingMadeAndNoOneElses() {
    var incus =
        new ScriptedShellExecutor(new ShellExec.Result(0, "[]", ""))
            .onOk(
                "incus list --format json",
                "["
                    + instance("remade", bench.samId, false, "2026-11-27T11:00:00Z")
                    + ", "
                    + instance("whole", bench.samId, true, "2026-11-27T09:00:00Z")
                    + ", "
                    + instance("toms", bench.tomId, true, "2026-11-27T12:00:00Z")
                    + ", "
                    + TestWorkspaces.currentTemplate(
                        project -> Optional.of(WorkspaceDoorsTest.ACME), "acme")
                    + ", "
                    + instance("s-12", bench.samId, true, "2026-11-27T13:00:00Z")
                        .replace(
                            "\"user.sail.owner\":",
                            "\"user.sail.spec\": \"s-12\", \"user.sail.owner\":")
                    + "]");
    var holder = ThreadWorkspaces.holder(new BoxInstances(incus));

    assertTrue(holder.holds(bench.samId, "acme", "remade", null));
    assertTrue(holder.holds(bench.samId, "acme", "whole", null));
    assertFalse(holder.holds(bench.samId, "beta", "whole", null));
    assertFalse(holder.holds(bench.samId, "acme", "gone", null));
    assertFalse(holder.holds(bench.samId, "acme", "toms", null));
    assertFalse(holder.holds(bench.samId, "acme", "s-12", null));
  }

  private static String instance(String name, String ownerId, boolean ready, String lastUsed) {
    return """
        {"name": "acme-%s", "status": "Running", "type": "container", "last_used_at": "%s",
         "config": {"user.sail.project": "acme", "user.sail.workspace": "%s",%s
                    "user.sail.owner": "x", "user.sail.owner_id": "%s"},
         "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}"""
        .formatted(
            name, lastUsed, name, ready ? " \"user.sail.ready\": \"1762941601000\"," : "", ownerId);
  }

  /**
   * The thread's agent taken out, which ends its conversation, and asked back in by a mention: the
   * next turn opens a new conversation.
   */
  private void again(String threadId, String clientId, String text) {
    var fake = bench.chat.says(INIT, ENDS);
    bench.executor.quiesce();
    bench.stores.agents().removeAgent(bench.samId, threadId, "claude-code");
    bench.turns.settle();
    bench.executor.quiesce();
    over(fake);
    bench.post(
        bench.samId,
        threadId,
        clientId,
        text,
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of("claude-code"));
    bench.executor.quiesce();
  }

  private ThreadStore.Thread threadOf(String threadId) {
    return bench.stores.threads().thread(bench.samId, threadId).value();
  }

  private Object computerOf(String personId, String threadId) {
    return MessagingObjects.threadObject(
            bench.stores.threads().thread(personId, threadId).value(), false)
        .get("computer");
  }

  /** The {@code computer} of each {@code computer.changed} of {@code threadId}, in order. */
  private static List<Object> changedComputers(
      List<StreamConnection.Delivery> deliveries, String threadId) {
    return deliveries.stream()
        .filter(delivery -> delivery.event() != null)
        .filter(delivery -> delivery.event().type() == StreamLog.EventType.COMPUTER_CHANGED)
        .filter(delivery -> threadId.equals(delivery.event().threadId()))
        .map(delivery -> YamlUtil.parseMap(delivery.event().payload()).get("object"))
        .map(Object.class::cast)
        .toList();
  }
}
