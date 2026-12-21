/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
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
 * A thread's files ticket ({@code POST /v1/threads/{t}/files:ticket}): its owner's alone, asked of
 * the terminal door for the thread's running computer, every refusal in its order and words, and
 * nothing ever made or started by asking.
 */
class ThreadFilesTest {

  private static final String NOT_OWNER =
      "Only this thread's owner opens its files. Ask them, or start a thread of your own.";

  @TempDir Path dir;
  private ThreadBench bench;
  private ThreadHttp http;
  private final List<String> asked = new ArrayList<>();
  private final AtomicReference<PtyMessage> answer =
      new AtomicReference<>(new PtyMessage.Ticket("tkt-files"));

  @BeforeEach
  void setUp() {
    bench = new ThreadBench(dir);
  }

  @AfterEach
  void tearDown() {
    if (http != null) {
      http.close();
    }
    bench.close();
  }

  /**
   * Serves the bench over {@code network}, once a test: the server's tokens are written to the
   * bench's database, so a second server over it would write them twice.
   */
  private void serve(SailApiServer.PrivateNetwork network) throws Exception {
    http = new ThreadHttp(bench, network);
  }

  /**
   * The owner's files ticket to the thread's running computer is the door's, asked for its
   * workspace with the owner's own credential, answered {@code 201} with the store's cursor, the
   * terminal ticket's shape without its session; nothing is written or made.
   */
  @Test
  void theOwnersTicketIsTheDoorsForTheComputersWorkspace() throws Exception {
    serve(door());
    var thread = runningThread("th-f1");
    var events = bench.stores.streamLog().position();
    var made = List.copyOf(bench.computers.broughtUp);

    var ticket = files(thread, "sam");

    assertEquals(201, ticket.statusCode(), ticket.body());
    var name = ThreadBench.computerOf(thread);
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "ticket",
            "tkt-files",
            "address",
            "127.0.0.1:7900",
            "expires_at",
            DateTimeUtils.format(DateTimeUtils.now().plus(PtyMessage.TICKET_LIFE)),
            "place",
            Map.of("project", "acme", "workspace", name)),
        YamlUtil.parseMap(ticket.body()));
    assertEquals(Optional.of(Long.toString(events)), ticket.headers().firstValue("Seq"));
    assertEquals(List.of(http.tokenFor("sam") + " files acme " + name), asked);
    assertEquals(events, bench.stores.streamLog().position(), "nothing written");
    assertEquals(made, bench.computers.broughtUp, "nothing made");
  }

  /** A thread bound before V5 opens the files of the owner's workspace it shares. */
  @Test
  void aThreadSharingItsOwnersWorkspaceOpensThatWorkspacesFiles() throws Exception {
    serve(door());
    var thread = plainThread("th-f2");
    bench.share(thread, "try");

    var ticket = files(thread, "sam");

    assertEquals(201, ticket.statusCode(), ticket.body());
    assertEquals(
        Map.of("project", "acme", "workspace", "try"),
        YamlUtil.parseMap(ticket.body()).get("place"));
    assertEquals(List.of(http.tokenFor("sam") + " files acme try"), asked);
  }

  /**
   * Another member who sees the thread is refused in words, an admin who is not its owner no
   * differently; a restricted thread a member does not take part in is not found to them.
   */
  @Test
  void onlyTheThreadsOwnerOpensItsFiles() throws Exception {
    serve(door());
    var thread = runningThread("th-f3");
    bench.stores.channels().addMember(bench.samId, bench.acmeChannel.id(), bench.adaId);
    var restricted =
        bench
            .stores
            .threads()
            .createThread(
                bench.samId,
                bench.acmeChannel.id(),
                "th-f3r",
                "Mine",
                "Hi",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value()
            .id();

    assertRefused(403, "forbidden", NOT_OWNER, files(thread, "tom"));
    assertRefused(403, "forbidden", NOT_OWNER, files(thread, "ada"));
    assertRefused(404, "not_found", "Thread not found.", files(restricted, "tom"));
    assertEquals(List.of(), asked);
  }

  /** A thread with no computer is refused in words, and asking makes none. */
  @Test
  void aThreadWithNoComputerIsRefusedAndNoneIsMade() throws Exception {
    serve(door());
    var thread = plainThread("th-f4");

    assertRefused(
        409,
        "conflict",
        "This thread has no computer yet: start it to open its files.",
        files(thread, "sam"));
    bench.executor.quiesce();
    assertEquals(List.of(), bench.computers.broughtUp);
    assertEquals(List.of(), asked);
  }

  /** A computer that is no longer its owner's workspace is gone, never named to them. */
  @Test
  void aComputerNoLongerTheOwnersIsGone() throws Exception {
    serve(door());
    var thread = runningThread("th-f5");
    bench.chat.incus.onOk(
        "incus list --format json",
        "["
            + ChatBench.workspace(
                ThreadBench.computerOf(thread),
                "tom",
                bench.chat.fdes.byHandle("tom").orElseThrow().id())
            + "]");

    assertRefused(
        409,
        "conflict",
        "This thread's computer is gone: Start computer creates another.",
        files(thread, "sam"));
    assertEquals(List.of(), asked);
  }

  /**
   * A runner with no terminal door offers no files: not found, as its terminal, once the thread is
   * known to have a computer of its owner's, and before the credential is read.
   */
  @Test
  void aRunnerWithNoDoorOffersNoFiles() throws Exception {
    serve(SailApiServer.PrivateNetwork.NONE);
    var thread = runningThread("th-f6");
    var none = plainThread("th-f6n");

    assertRefused(
        404,
        "terminal_not_offered",
        "This runner offers no terminal over the network; ask an admin.",
        files(thread, "sam"));
    assertRefused(
        404,
        "terminal_not_offered",
        "This runner offers no terminal over the network; ask an admin.",
        http.send("POST", path(thread), viewerToken(), null));
    assertRefused(
        409,
        "conflict",
        "This thread has no computer yet: start it to open its files.",
        files(none, "sam"));
  }

  /** A computer still starting is refused, and the request waits for nothing. */
  @Test
  void aStartingComputerIsRefused() throws Exception {
    serve(door());
    var thread = plainThread("th-f7");
    bench.executor.hold();
    start(thread);

    var refused = files(thread, "sam");

    bench.executor.release();
    bench.executor.quiesce();
    assertRefused(
        409,
        "conflict",
        "This thread's computer is starting: its files open once it runs.",
        refused);
    assertEquals(List.of(), asked);
  }

  /** A computer whose start failed is refused, pointing at Start Computer, which tries again. */
  @Test
  void aFailedComputerIsRefused() throws Exception {
    serve(door());
    var thread = plainThread("th-f8");
    bench.computers.failure = new IllegalArgumentException("No pool.");
    start(thread);
    bench.executor.quiesce();

    assertRefused(
        409,
        "conflict",
        "This thread's computer could not start: Start computer tries again.",
        files(thread, "sam"));
    assertEquals(List.of(), asked);
  }

  /**
   * A stopped computer is refused in the code the door gives a stopped workspace's files, and is
   * not started: nothing brought up, no {@code computer.changed}, still stopped.
   */
  @Test
  void aStoppedComputerIsRefusedAndNotStarted() throws Exception {
    serve(door());
    var thread = runningThread("th-f9");
    bench
        .stores
        .computers()
        .moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    var stream = bench.openStream(bench.samId);
    bench.drain(stream);
    var made = List.copyOf(bench.computers.broughtUp);
    var events = bench.stores.streamLog().position();

    var refused = files(thread, "sam");
    bench.executor.quiesce();

    assertRefused(
        409,
        "workspace_stopped",
        "This thread's computer is stopped: start it to open its files.",
        refused);
    assertEquals(made, bench.computers.broughtUp, "nothing brought up");
    assertEquals(
        List.of(),
        bench.drain(stream).stream()
            .filter(delivery -> delivery.event() != null)
            .map(delivery -> delivery.event().type())
            .filter(StreamLog.EventType.COMPUTER_CHANGED::equals)
            .toList());
    assertEquals(events, bench.stores.streamLog().position(), "nothing written");
    assertEquals(
        ComputerStore.State.STOPPED,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());
    assertEquals(List.of(), asked);
  }

  /** A files ticket saves, uploads and deletes: a read-only credential is refused it. */
  @Test
  void aReadOnlyCredentialIsRefused() throws Exception {
    serve(door());
    var thread = runningThread("th-f10");

    var refused = http.send("POST", path(thread), viewerToken(), null);

    assertRefused(403, "read_only_credential", "This credential is read-only.", refused);
    assertEquals(List.of(), asked);
  }

  /**
   * Whose the thread is comes before whether it has a computer, and the credential before the
   * computer's state.
   */
  @Test
  void theOwnerComesBeforeTheComputerAndTheCredentialBeforeItsState() throws Exception {
    serve(door());
    var none = plainThread("th-f11");
    var stopped = runningThread("th-f11s");
    bench
        .stores
        .computers()
        .moved(stopped, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);

    assertRefused(403, "forbidden", NOT_OWNER, files(none, "tom"));
    assertRefused(
        403,
        "read_only_credential",
        "This credential is read-only.",
        http.send("POST", path(stopped), viewerToken(), null));
  }

  /** The host's own refusals pass through in its words and kind. */
  @Test
  void theHostsRefusalsPassThrough() throws Exception {
    serve(door());
    var thread = runningThread("th-f12");

    answer.set(
        new PtyMessage.TicketRefused(
            PtyMessage.TicketRefusal.FORBIDDEN,
            "Only the workspace's owner opens its files.",
            Remedy.of("Ask its owner.")));
    assertRefused(
        403, "forbidden", "Only the workspace's owner opens its files.", files(thread, "sam"));
    answer.set(
        new PtyMessage.TicketRefused(
            PtyMessage.TicketRefusal.STOPPED,
            "The workspace is stopped.",
            Remedy.of("Start it first.")));
    assertRefused(409, "workspace_stopped", "The workspace is stopped.", files(thread, "sam"));
  }

  /** The route takes no body and no query: any field or parameter is refused. */
  @Test
  void aBodyFieldOrAQueryParameterIsRefused() throws Exception {
    serve(door());
    var thread = runningThread("th-f13");

    var withBody =
        http.send("POST", path(thread), http.tokenFor("sam"), Map.of("workspace", "try"));
    var withQuery = http.send("POST", path(thread) + "?workspace=try", http.tokenFor("sam"), null);

    assertEquals(List.of(422, 422), List.of(withBody.statusCode(), withQuery.statusCode()));
    assertEquals(
        List.of("Unknown field 'workspace'.", "Unknown query parameter 'workspace'."),
        List.of(errorOf(withBody).get("message"), errorOf(withQuery).get("message")));
    assertEquals(List.of(), asked);
  }

  /**
   * A files ticket reads what reading the thread's computer reads (the store's one read of the
   * owned thread) and writes nothing.
   */
  @Test
  void aTicketReadsTheThreadOnceAndWritesNothing() throws Exception {
    serve(door());
    var thread = runningThread("th-f14");
    var door =
        new TerminalTickets(
            (credential, action, target, workspace) -> new PtyMessage.Ticket("tkt-files"),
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
    var sam = new Actor("sam", Role.MEMBER, Actor.Lane.API);
    var events = bench.stores.streamLog().position();
    var before = bench.chat.db.statements();
    computers.computer(bench.samId, thread);
    var read = bench.chat.db.statements() - before;

    var ticket = Actor.call(sam, () -> computers.files(bench.samId, "tok", thread));

    assertEquals(List.of(5L, 5L), List.of(read, bench.chat.db.statements() - before - read));
    assertEquals(events, bench.stores.streamLog().position(), "nothing written");
    assertEquals(Optional.empty(), ticket.session());
  }

  private SailApiServer.PrivateNetwork door() {
    TerminalTickets.Host host =
        (credential, action, target, workspace) -> {
          asked.add(credential + " " + action.wire() + " " + target + " " + workspace);
          return answer.get();
        };
    return new SailApiServer.PrivateNetwork(
        Optional.empty(),
        Optional.of(new TerminalTickets(host, new InetSocketAddress("127.0.0.1", 7900))));
  }

  private String plainThread(String clientId) {
    return bench
        .stores
        .threads()
        .createThread(
            bench.samId,
            bench.acmeChannel.id(),
            clientId,
            "T " + clientId,
            "Hi",
            ThreadStore.Visibility.CHANNEL,
            List.of())
        .value()
        .id();
  }

  private String runningThread(String clientId) throws Exception {
    var thread = plainThread(clientId);
    start(thread);
    bench.executor.quiesce();
    assertEquals(
        ComputerStore.State.RUNNING,
        bench.stores.threads().thread(bench.samId, thread).value().computer().state());
    return thread;
  }

  private void start(String thread) throws Exception {
    assertEquals(
        202,
        http.send("POST", "/v1/threads/" + thread + "/computer:start", http.tokenFor("sam"), null)
            .statusCode());
  }

  private HttpResponse<String> files(String thread, String handle) throws Exception {
    return http.send("POST", path(thread), http.tokenFor(handle), null);
  }

  private static String path(String thread) {
    return "/v1/threads/" + thread + "/files:ticket";
  }

  /** A read-only credential of the thread's owner. */
  private String viewerToken() {
    return new TokenStore(bench.chat.db)
        .create("tok-sam-viewer", "viewer", bench.samId, null)
        .token();
  }

  private static Map<?, ?> errorOf(HttpResponse<String> answer) {
    return (Map<?, ?>) YamlUtil.parseMap(answer.body()).get("error");
  }

  private static void assertRefused(
      int status, String code, String words, HttpResponse<String> answer) {
    assertEquals(status, answer.statusCode(), answer.body());
    assertEquals(
        List.of(code, words), List.of(errorOf(answer).get("code"), errorOf(answer).get("message")));
  }
}
