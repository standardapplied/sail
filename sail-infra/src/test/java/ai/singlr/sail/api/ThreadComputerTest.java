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

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.net.InetSocketAddress;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * A thread's computer (MODEL.md, threads rule 6): the owner's workspace its agent's first turn ran
 * in, given to the thread by that turn's own {@code thread.changed} to everyone who sees the
 * thread, and kept for every turn after while the owner has it.
 */
class ThreadComputerTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final Map<String, Object> NONE = Map.of("kind", "none", "state", "none");
  private static final Map<String, Object> WORKSPACE =
      Map.of("kind", "workspace", "state", "running");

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
   * Before a turn a thread has no computer; its first turn's {@code thread.changed} names the
   * owner's workspace, the same bytes to the owner and to another member, and every read of the
   * thread says it from then on.
   */
  @Test
  void theFirstTurnGivesTheThreadItsOwnersWorkspaceToldToEveryoneWhoSeesIt() {
    var sam = bench.openStream(bench.samId);
    var tom = bench.openStream(bench.tomId);
    var plain =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-plain", "Plain", "No agent", List.of());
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

    var bound = WORKSPACE;
    assertEquals(List.of(bound), changedComputers(bench.drain(sam), thread.id()));
    assertEquals(List.of(bound), changedComputers(bench.drain(tom), thread.id()));
    assertEquals(bound, computerOf(bench.tomId, thread.id()));
    assertEquals(
        new ThreadStore.Computer("acme", "try"),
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
   * A new conversation of the thread's agent runs in the thread's computer while its owner has it,
   * though a newer workspace of theirs is there; once it is gone, in their newest, which the turn
   * gives the thread in its place.
   */
  @Test
  void aThreadKeepsItsComputerWhileItsOwnerHasItAndTakesTheirNewestOnceItIsGone() {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-c2", "Keep", "First", List.of("claude-code"));
    bench.executor.quiesce();
    assertEquals("acme-try", bench.chat.processes.starts.getLast().container());
    bench.chat.processes.container().holdsInstance("acme-newer");
    bench.chat.incus.onOk("incus list ^acme-newer$", "[" + newer() + "]");
    bench.chat.incus.onOk(
        "incus list --format json",
        "["
            + ChatBench.workspace("try", "sam", bench.samId)
            + ", "
            + newer()
            + ", "
            + ChatBench.workspace("tom", "tom", bench.tomId)
            + "]");

    again(thread.id(), "msg-c2-again", "Again");

    assertEquals(2, bench.chat.processes.starts.size());
    assertEquals("acme-try", bench.chat.processes.starts.getLast().container());
    assertEquals(new ThreadStore.Computer("acme", "try"), threadOf(thread.id()).computer());

    bench.chat.incus.onOk(
        "incus list --format json",
        "[" + newer() + ", " + ChatBench.workspace("tom", "tom", bench.tomId) + "]");
    var sam = bench.openStream(bench.samId);
    bench.drain(sam);

    again(thread.id(), "msg-c2-gone", "Its workspace is gone");

    assertEquals(3, bench.chat.processes.starts.size());
    assertEquals("acme-newer", bench.chat.processes.starts.getLast().container());
    assertEquals(new ThreadStore.Computer("acme", "newer"), threadOf(thread.id()).computer());
    assertEquals(
        List.of(WORKSPACE),
        changedComputers(bench.drain(sam), thread.id()).stream().distinct().toList());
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

    assertEquals(List.of(WORKSPACE), changedComputers(bench.drain(sam), threadId));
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

      assertEquals(WORKSPACE, YamlUtil.parseMap(read.body()).get("computer"));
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
              "project",
              "acme",
              "workspace",
              "try"),
          YamlUtil.parseMap(sams.body()));
      assertEquals(
          Optional.of(Long.toString(bench.stores.streamLog().position())),
          sams.headers().firstValue("Seq"));
      assertEquals(409, none.statusCode());
      assertEquals(
          "This thread has no computer yet: its agent's first turn gives it one.",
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

      bench.chat.incus.onOk(
          "incus list --format json",
          "["
              + ChatBench.workspace(
                  "try", "tom", bench.chat.fdes.byHandle("tom").orElseThrow().id())
              + "]");
      var gone = http.send("GET", computer(thread.id()), sam, null);
      var goneTicket = http.send("POST", path, sam, Map.of());
      assertEquals(List.of(409, 409), List.of(gone.statusCode(), goneTicket.statusCode()));
      assertEquals(
          List.of(
              "This thread's computer is gone: its agent's next turn gives it another.",
              "This thread's computer is gone: its agent's next turn gives it another."),
          List.of(errorOf(gone).get("message"), errorOf(goneTicket).get("message")));
      assertFalse(gone.body().contains("try"), "another person's workspace is never named");
      assertFalse(
          MessagingRouter.Turns.none(bench.stores).holds(bench.samId, "acme", "try"),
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
    var computers =
        new ThreadComputers(
            bench.stores.threads(), bench.chat.fdes, Optional.of(door), bench.turns);
    var agent = new PtyMessage.Agent("claude-code", "default", false, false);
    listed.set(
        List.of(
            session("app-agent", "sam", 0, agent, 5),
            session("app-held", "sam", 1, null, 4),
            session("app-toms", "tom", 0, null, 3),
            session("app-shell", "sam", 0, null, 2),
            session("app-older", "sam", 0, null, 1)));

    var chosen = computers.terminal(bench.samId, "tok", thread.id(), null, false);
    var held = computers.terminal(bench.samId, "tok", thread.id(), "app-held", false);
    var opened = computers.terminal(bench.samId, "tok", thread.id(), null, true);
    listed.set(List.of(session("app-agent", "sam", 0, agent, 5)));
    var fresh = computers.terminal(bench.samId, "tok", thread.id(), null, false);
    var gone =
        assertThrows(
            MessagingNotFoundException.class,
            () -> computers.terminal(bench.samId, "tok", thread.id(), "app-gone", false));
    var agents =
        assertThrows(
            MessagingNotFoundException.class,
            () -> computers.terminal(bench.samId, "tok", thread.id(), "app-agent", false));
    var toms =
        assertThrows(
            MessagingRefusedException.class,
            () -> computers.terminal(bench.tomId, "tok", thread.id(), null, false));

    assertEquals(
        List.of("app-shell", "attach"), List.of(chosen.session(), chosen.toMap().get("start")));
    assertEquals("app-held", held.session());
    assertEquals(List.of(true, true), List.of(opened.opens(), fresh.opens()));
    assertEquals(Map.of("project", "acme", "workspace", "try"), opened.toMap().get("place"));
    assertEquals(
        List.of("attach app-shell ", "attach app-held ", "open acme try", "open acme try"), asked);
    assertEquals(
        "No live session 'app-gone' of yours in this thread's computer.", gone.getMessage());
    assertEquals(
        "No live session 'app-agent' of yours in this thread's computer.",
        agents.getMessage(),
        "an agent's session is never a terminal to attach");
    assertEquals("Only the thread's owner opens its Terminal and Files.", toms.getMessage());
  }

  private static PtyMessage.SessionInfo session(
      String name, String opener, int attached, PtyMessage.Agent agent, long created) {
    return new PtyMessage.SessionInfo(
        name,
        "i-" + name,
        true,
        attached,
        "",
        "",
        List.of("bash", "-l"),
        "acme",
        "try",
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
   * A thread's workspace still being made (no ready mark) is kept, never left for a newer whole
   * one, and none is taken that is not whole; another person's is never found, nor a spec's
   * workspace of theirs (its runs are operated by whoever operates the spec's runs), even bound.
   */
  @Test
  void theFinderKeepsABoundWorkspaceBeingMadeAndTakesOnlyAWholeOneOtherwise() throws Exception {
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
                    + instance("s-12", bench.samId, true, "2026-11-27T13:00:00Z")
                        .replace(
                            "\"user.sail.owner\":",
                            "\"user.sail.spec\": \"s-12\", \"user.sail.owner\":")
                    + "]");
    var finder = ThreadWorkspaces.finder(new BoxInstances(incus));

    assertEquals(Optional.of("remade"), finder.find(bench.samId, "acme", "remade"));
    assertEquals(Optional.of("whole"), finder.find(bench.samId, "acme", null));
    assertEquals(Optional.of("whole"), finder.find(bench.samId, "acme", "gone"));
    assertEquals(Optional.of("whole"), finder.find(bench.samId, "acme", "toms"));
    assertEquals(Optional.of("whole"), finder.find(bench.samId, "acme", "s-12"));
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

  private String newer() {
    return """
        {"name": "acme-newer", "status": "Running", "type": "container",
         "last_used_at": "2026-11-27T10:00:00Z",
         "config": {"user.sail.project": "acme", "user.sail.workspace": "newer",
                    "user.sail.ready": "1762941601000",
                    "user.sail.owner": "sam", "user.sail.owner_id": "%s"},
         "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}"""
        .formatted(bench.samId);
  }

  private ThreadStore.Thread threadOf(String threadId) {
    return bench.stores.threads().thread(bench.samId, threadId).value();
  }

  private Object computerOf(String personId, String threadId) {
    return MessagingObjects.threadObject(
            bench.stores.threads().thread(personId, threadId).value(), false)
        .get("computer");
  }

  /**
   * The {@code computer} of each {@code thread.changed} of {@code threadId} delivered, in order.
   */
  private static List<Object> changedComputers(
      List<StreamConnection.Delivery> deliveries, String threadId) {
    return deliveries.stream()
        .filter(delivery -> delivery.event() != null)
        .filter(delivery -> delivery.event().type() == StreamLog.EventType.THREAD_CHANGED)
        .filter(delivery -> threadId.equals(delivery.event().threadId()))
        .map(delivery -> YamlUtil.parseMap(delivery.event().payload()).get("object"))
        .map(object -> ((Map<?, ?>) object).get("computer"))
        .map(Object.class::cast)
        .toList();
  }
}
