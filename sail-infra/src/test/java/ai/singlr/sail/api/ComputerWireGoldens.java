/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import java.net.InetSocketAddress;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Records a thread's own computer's HTTP and stream golden examples for {@link WireGoldensTest}
 * (V5b): its owner's start, answered at once and again, read while it starts and once it failed,
 * the four states its event tells, and the refusals of a start: another person, a channel with no
 * Environment, the owner's running cap; and a files ticket's refusals while the thread has no
 * computer and once it is stopped.
 */
final class ComputerWireGoldens {

  private static final Duration WAIT = Duration.ofSeconds(10);
  private static final String WHY =
      "Incus could not clone the channel's template: the storage pool is full.";

  /** The titles of the threads whose computers run when the owner is at the cap. */
  private static final List<String> CAPPED =
      List.of(
          "Fix the flaky upload test", "Docs for the release", "Bump the SDK", "Try Postgres 17");

  /** What the stopped computer holds when its owner looks: work in one repository, one missing. */
  private static final Holdings HOLDING =
      new Holdings(
          List.of(
              new Holdings.Repository(
                  "workspace/app",
                  false,
                  new Holdings.Listed(List.of("src/upload.ts", "src/upload.test.ts"), 2),
                  new Holdings.Listed(List.of("notes.md"), 1),
                  new Holdings.Listed(List.of(), 0),
                  new Holdings.Listed(List.of("4f2a9c1 Retry the upload on a 503"), 1),
                  ""),
              new Holdings.Repository(
                  "workspace/docs",
                  true,
                  new Holdings.Listed(List.of(), 0),
                  new Holdings.Listed(List.of(), 0),
                  new Holdings.Listed(List.of(), 0),
                  new Holdings.Listed(List.of(), 0),
                  "")),
          Optional.empty());

  private ComputerWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String ownerPin, String otherPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(bench.samId, ownerPin);
      recorder.pinId(bench.tomId, otherPin);
      bench.computers.readiness = new ComputerMaker.Ready("v4");
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      try (var live = http.openStream("/v1/stream", sam)) {
        assertEquals("hello", live.nextFrame(WAIT).event());
        assertEquals("live", live.nextFrame(WAIT).event());
        var thread = thread(bench, "th-computer");
        live.nextFrame(WAIT);
        live.nextFrame(WAIT);

        bench.executor.hold();
        recorder.record(http::send, "thread-computer-start", "POST", start(thread), sam, null);
        recorder.recordFrame("stream-computer-changed-starting", changed(live));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));
        recorder.record(http::send, "thread-computer-starting", "GET", computer(thread), sam, null);
        recorder.record(
            http::send, "thread-computer-start-again", "POST", start(thread), sam, null);
        recorder.record(
            http::send, "refusal-computer-start-not-owner", "POST", start(thread), tom, null);
        bench.executor.release();
        bench.executor.quiesce();
        recorder.recordFrame("stream-computer-changed-running", changed(live));

        var failing = thread(bench, "th-computer-failing");
        live.nextFrame(WAIT);
        live.nextFrame(WAIT);
        bench.computers.failure = new IllegalArgumentException(WHY);
        http.send("POST", start(failing), sam, null);
        bench.executor.quiesce();
        assertEquals("computer.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("message.added", live.nextFrame(WAIT).json().get("type"));
        recorder.recordFrame("stream-computer-changed-failed", changed(live));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));
        recorder.record(http::send, "thread-computer-failed", "GET", computer(failing), sam, null);
        bench.computers.failure = null;

        bench.computers.running.remove(
            new ComputerMaker.Place("acme", ComputerRules.nameOf(thread)));
        var lifecycle =
            new ComputerLifecycle(
                bench.stores.computers(),
                bench.computers,
                new ComputerStarts(
                    bench.stores.computers(),
                    bench.computers,
                    bench.computers.machines().people(),
                    ComputerRules.RUNNING_CAP,
                    bench.executor,
                    woken -> {},
                    () -> false),
                bench.chat.clock);
        lifecycle.sweep();
        lifecycle.sweep();
        recorder.recordFrame("stream-computer-changed-none", changed(live));
      }

      bench.computers.projects.remove("acme");
      recorder.record(
          http::send,
          "refusal-computer-start-no-environment",
          "POST",
          start(thread(bench, "th-computer-unset")),
          sam,
          null);
      bench.computers.projects.add("acme");
      var running = new ArrayList<String>();
      for (var i = 0; i < ComputerRules.RUNNING_CAP; i++) {
        running.add(thread(bench, "th-computer-" + i, CAPPED.get(i)));
        http.send("POST", start(running.getLast()), sam, null);
      }
      var over = thread(bench, "th-computer-over");
      recorder.record(
          http::send, "refusal-computer-start-over-cap", "POST", start(over), sam, null);
      recorder.record(
          http::send, "refusal-thread-files-no-computer", "POST", files(over), sam, null);
      bench.executor.quiesce();
      bench
          .stores
          .computers()
          .moved(running.getFirst(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
      recorder.record(
          http::send, "refusal-thread-files-stopped", "POST", files(running.getFirst()), sam, null);
    }
  }

  /**
   * Records a thread's computer stopped and deleted by its owner (V8 rule 16), after every other
   * example so none of theirs moves: the stop answered at once, another person's refused, the stop
   * told; the look at what the stopped computer holds, a delete refused without the owner's word,
   * and the delete with it.
   */
  static void recordEnds(
      Path dir, WireGoldensTest.Recorder recorder, String ownerPin, String otherPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(bench.samId, ownerPin);
      recorder.pinId(bench.tomId, otherPin);
      bench.computers.readiness = new ComputerMaker.Ready("v4");
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      try (var live = http.openStream("/v1/stream", sam)) {
        assertEquals("hello", live.nextFrame(WAIT).event());
        assertEquals("live", live.nextFrame(WAIT).event());
        var thread = thread(bench, "th-computer-ends", "Fix the flaky upload test");
        live.nextFrame(WAIT);
        live.nextFrame(WAIT);
        http.send("POST", start(thread), sam, null);
        bench.executor.quiesce();
        changed(live);
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));
        changed(live);

        bench.executor.hold();
        recorder.record(http::send, "thread-computer-stop", "POST", stop(thread), sam, null);
        recorder.record(
            http::send, "refusal-computer-stop-not-owner", "POST", stop(thread), tom, null);
        bench.executor.release();
        bench.executor.quiesce();
        recorder.recordFrame("stream-computer-changed-stopped", changed(live));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

        bench.computers.holdings.put(
            new ComputerMaker.Place("acme", ComputerRules.nameOf(thread)), HOLDING);
        var looked =
            recorder.record(
                http::send, "thread-computer-holdings", "GET", holdings(thread), sam, null);
        recorder.record(
            http::send, "refusal-computer-delete-holds-work", "POST", delete(thread), sam, null);
        recorder.record(
            http::send,
            "thread-computer-delete",
            "POST",
            delete(thread),
            sam,
            Map.of("confirm", looked.get("confirm")));
        bench.executor.quiesce();
        assertEquals("none", ((Map<?, ?>) changed(live).json().get("object")).get("state"));
      }
    }
  }

  /** The name a golden gives a newly opened terminal session, which the server names at random. */
  private static final String OPENED_SESSION = "app-0a1b2c3d";

  /**
   * Records {@code GET /v1/threads/{t}/terminal/sessions}, {@code PATCH
   * /v1/threads/{t}/terminal/sessions/{session}}, {@code GET /v1/terminals}, and {@code POST
   * /v1/threads/{t}/terminal:ticket} ({@code open: true}) golden examples (H4, I2, I4, I21).
   */
  static void recordTerminals(
      Path dir, WireGoldensTest.Recorder recorder, String ownerPin, String otherPin)
      throws Exception {
    Files.createDirectories(dir);
    var sessions = new AtomicReference<List<PtyMessage.SessionInfo>>(List.of());
    var door =
        new SailApiServer.PrivateNetwork(
            Optional.empty(),
            Optional.of(
                new TerminalTickets(
                    new TerminalTickets.Host() {
                      @Override
                      public PtyMessage ticket(
                          String credential,
                          PtyMessage.TicketAction action,
                          String target,
                          String workspace) {
                        return new PtyMessage.Ticket("tkt-golden");
                      }

                      @Override
                      public PtyMessage sessions(String credential) {
                        return new PtyMessage.Sessions(sessions.get(), null);
                      }
                    },
                    new InetSocketAddress("127.0.0.1", 7900))));
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, door)) {
      recorder.pinId(bench.samId, ownerPin);
      recorder.pinId(bench.tomId, otherPin);
      bench.computers.readiness = new ComputerMaker.Ready("v4");
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var serviceToken = new TokenStore(bench.chat.db).create("tok-service", "admin").token();

      var thread = thread(bench, "th-terminals", "Fix the flaky upload test");
      http.send("POST", start(thread), sam, null);
      bench.executor.quiesce();
      var ws = ComputerRules.nameOf(thread);
      var nowMs = DateTimeUtils.now().toEpochMilli();
      var claude = new PtyMessage.Agent("claude-code", "default", true, false);
      sessions.set(
          List.of(
              new PtyMessage.SessionInfo(
                  "app-claude",
                  "i-claude",
                  true,
                  0,
                  "",
                  "",
                  List.of("claude"),
                  "acme",
                  ws,
                  "sam",
                  nowMs,
                  null,
                  claude),
              new PtyMessage.SessionInfo(
                  "app-shell",
                  "i-shell",
                  true,
                  0,
                  "",
                  "",
                  List.of("bash", "-l"),
                  "acme",
                  ws,
                  "sam",
                  nowMs - 60_000L,
                  null,
                  PtyMessage.Agent.NONE),
              new PtyMessage.SessionInfo(
                  "app-held",
                  "i-held",
                  true,
                  1,
                  "sam",
                  "",
                  List.of("bash", "-l"),
                  "acme",
                  ws,
                  "sam",
                  nowMs - 120_000L,
                  null,
                  PtyMessage.Agent.NONE,
                  new PtyMessage.Program("node", "codex"))));

      try (var live = http.openStream("/v1/stream", sam)) {
        live.live(WAIT);
        recorder.record(
            http::send,
            "thread-terminal-session-renamed",
            "PATCH",
            "/v1/threads/" + thread + "/terminal/sessions/app-claude",
            sam,
            Map.of("title", "API server"));
        var sessionsChanged = live.nextFrame(WAIT);
        assertEquals("terminal.sessions.changed", sessionsChanged.json().get("type"));
        recorder.recordFrame("stream-terminal-sessions-changed", sessionsChanged);
      }
      recorder.record(
          http::send,
          "thread-terminal-sessions",
          "GET",
          "/v1/threads/" + thread + "/terminal/sessions",
          sam,
          null);
      recorder.record(http::send, "terminals", "GET", "/v1/terminals", sam, null);

      sessions.set(
          List.of(
              new PtyMessage.SessionInfo(
                  "app-claude",
                  "i-claude",
                  true,
                  0,
                  "",
                  "",
                  List.of("claude"),
                  "acme",
                  ws,
                  "sam",
                  nowMs,
                  null,
                  claude,
                  PtyMessage.Program.NONE,
                  new PtyMessage.Attention(
                      "blocked", "permission", "", "trust this folder", nowMs)),
              new PtyMessage.SessionInfo(
                  "app-shell",
                  "i-shell",
                  true,
                  0,
                  "",
                  "",
                  List.of("bash", "-l"),
                  "acme",
                  ws,
                  "sam",
                  nowMs - 60_000L,
                  null,
                  PtyMessage.Agent.NONE,
                  PtyMessage.Program.NONE,
                  new PtyMessage.Attention(
                      "notification", "", "Codex", "Approval requested", nowMs - 5_000L)),
              new PtyMessage.SessionInfo(
                  "app-held",
                  "i-held",
                  true,
                  0,
                  "",
                  "",
                  List.of("bash", "-l"),
                  "acme",
                  ws,
                  "sam",
                  nowMs - 120_000L,
                  null,
                  PtyMessage.Agent.NONE,
                  new PtyMessage.Program("node", "codex"),
                  new PtyMessage.Attention("bell", "", "", "", nowMs - 10_000L))));
      recorder.record(
          http::send,
          "thread-terminal-sessions-attention",
          "GET",
          "/v1/threads/" + thread + "/terminal/sessions",
          sam,
          null);
      recorder.record(http::send, "terminals-attention", "GET", "/v1/terminals", sam, null);

      bench
          .stores
          .computers()
          .moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
      recorder.record(
          http::send,
          "thread-terminal-sessions-stopped",
          "GET",
          "/v1/threads/" + thread + "/terminal/sessions",
          sam,
          null);
      recorder.record(http::send, "terminals-empty", "GET", "/v1/terminals", tom, null);
      recorder.record(http::send, "terminals-stopped", "GET", "/v1/terminals", sam, null);
      recorder.record(
          http::send, "refusal-terminals-forbidden", "GET", "/v1/terminals", serviceToken, null);

      http.send("POST", start(thread), sam, null);
      bench.executor.quiesce();
      recorder.record(
          (method, path, token, body) -> {
            var answered = http.send(method, path, token, body);
            recorder.pinId(
                YamlUtil.parseMap(answered.body()).get("session").toString(), OPENED_SESSION);
            return answered;
          },
          "thread-terminal-ticket-open",
          "POST",
          "/v1/threads/" + thread + "/terminal:ticket",
          sam,
          Map.of("open", true));
      recorder.record(
          http::send,
          "thread-computer-patched",
          "PATCH",
          "/v1/threads/" + thread + "/computer",
          sam,
          Map.of("keep_alive", true));
      recorder.record(http::send, "terminals-keep-alive", "GET", "/v1/terminals", sam, null);
    }

    var localDir = dir.resolve("local-compute");
    Files.createDirectories(localDir);
    try (var localBench = new ThreadBench(localDir);
        var localHttp =
            new ThreadHttp(localBench, null, LocalComputeHost.fixed(true, 16, "linux", "amd64"))) {
      recorder.pinId(localBench.samId, ownerPin);
      var sam = localHttp.tokenFor("sam");
      recorder.record(localHttp::send, "runners-with-local", "GET", "/v1/runners", sam, null);
    }
  }

  /**
   * Records kept-sandbox creation (with and without first message), kept restart ({@code
   * keep_alive: true}), failed sandbox in {@code GET /v1/terminals}, and field-addressed create
   * refusals into {@code wire-next/} after all prior scenarios so canonical UUIDs stay stable.
   */
  static void recordKeptAndFailed(Path dir, WireGoldensTest.Recorder recorder, String ownerPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var localBench = new ThreadBench(dir);
        var localHttp =
            new ThreadHttp(localBench, null, LocalComputeHost.fixed(true, 16, "linux", "amd64"))) {
      recorder.pinId(localBench.samId, ownerPin);
      var sam = localHttp.tokenFor("sam");
      localBench.computers.readiness = new ComputerMaker.Ready("v4");
      var channelId = localBench.acmeChannel.id();
      localBench.executor.hold();
      var keptCreate =
          recorder.record(
              localHttp::send,
              "thread-created-kept-sandbox",
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "kept-box-1",
                  "title",
                  "Billing sandbox",
                  "text",
                  "Pinned billing workspace",
                  "visibility",
                  "restricted",
                  "agent",
                  "none",
                  "template",
                  "acme",
                  "runner_id",
                  "local",
                  "keep_alive",
                  true));
      var keptThreadId = keptCreate.get("id").toString();

      recorder.record(
          localHttp::send,
          "thread-created-kept-no-message",
          "POST",
          "/v1/channels/" + channelId + "/threads",
          sam,
          Map.of(
              "client_id",
              "kept-box-2",
              "title",
              "Ops terminal",
              "visibility",
              "restricted",
              "keep_alive",
              true));
      localBench.executor.release();
      localBench.executor.quiesce();

      localBench
          .stores
          .computers()
          .moved(keptThreadId, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
      localBench.executor.hold();
      recorder.record(
          localHttp::send,
          "thread-computer-start-kept",
          "POST",
          start(keptThreadId),
          sam,
          Map.of());
      localBench.executor.release();
      localBench.executor.quiesce();

      var failedThread = thread(localBench, "th-terminals-failed", "Broken migration sandbox");
      localBench.computers.failure = new IllegalArgumentException(WHY);
      localHttp.send("POST", start(failedThread), sam, null);
      localBench.executor.quiesce();
      localBench.computers.failure = null;
      recorder.record(localHttp::send, "terminals-failed", "GET", "/v1/terminals", sam, null);

      recorder.record(
          localHttp::send,
          "refusal-thread-create-runner-not-found",
          "POST",
          "/v1/channels/" + channelId + "/threads",
          sam,
          Map.of(
              "client_id",
              "kept-bad-runner",
              "title",
              "Bad host",
              "visibility",
              "restricted",
              "runner_id",
              "run_missing",
              "keep_alive",
              true));
      recorder.record(
          localHttp::send,
          "refusal-thread-create-template-not-found",
          "POST",
          "/v1/channels/" + channelId + "/threads",
          sam,
          Map.of(
              "client_id",
              "kept-bad-template",
              "title",
              "Bad template",
              "visibility",
              "restricted",
              "template",
              "unknown-tpl",
              "keep_alive",
              true));
    }
  }

  private static MessagingServerFixture.SseFrame changed(MessagingServerFixture.SseStream live)
      throws Exception {
    var frame = live.nextFrame(WAIT);
    assertEquals("computer.changed", frame.json().get("type"), YamlUtil.dumpJson(frame.json()));
    return frame;
  }

  private static String thread(ThreadBench bench, String clientId) {
    return thread(bench, clientId, "Build check");
  }

  private static String thread(ThreadBench bench, String clientId, String title) {
    return bench
        .stores
        .threads()
        .createThread(
            bench.samId,
            bench.acmeChannel.id(),
            clientId,
            title,
            "Run the tests.",
            ThreadStore.Visibility.CHANNEL,
            List.of())
        .value()
        .id();
  }

  private static String start(String thread) {
    return "/v1/threads/" + thread + "/computer:start";
  }

  private static String stop(String thread) {
    return "/v1/threads/" + thread + "/computer:stop";
  }

  private static String holdings(String thread) {
    return "/v1/threads/" + thread + "/computer/holdings";
  }

  private static String delete(String thread) {
    return "/v1/threads/" + thread + "/computer:delete";
  }

  private static String files(String thread) {
    return "/v1/threads/" + thread + "/files:ticket";
  }

  private static String computer(String thread) {
    return "/v1/threads/" + thread + "/computer";
  }
}
