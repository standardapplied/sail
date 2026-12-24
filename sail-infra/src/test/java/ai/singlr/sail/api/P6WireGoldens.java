/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.store.ProjectStore;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.channels.Pipe;
import java.nio.channels.ReadableByteChannel;
import java.nio.channels.WritableByteChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BiConsumer;

/**
 * Records Section P6 ({@code POST/GET/DELETE /v1/agents/{harness}/sign-in}) {@code wire-next/}
 * goldens for {@link WireGoldensTest}:
 *
 * <ul>
 *   <li>{@code agent-sign-in-start-claude.json}
 *   <li>{@code agent-sign-in-start-codex.json}
 *   <li>{@code agent-sign-in-start-antigravity.json}
 *   <li>{@code agent-sign-in-status.json}
 *   <li>{@code agent-sign-in-code-completed.json}
 *   <li>{@code refusal-agent-sign-in-code-malformed.json}
 *   <li>{@code refusal-agent-sign-in-code-refused.json}
 *   <li>{@code refusal-agent-sign-in-code-busy.json}
 *   <li>{@code refusal-agent-sign-in-code-timed-out.json}
 *   <li>{@code refusal-agent-sign-in-expired.json}
 *   <li>{@code agent-sign-in-cancelled.json}
 * </ul>
 */
final class P6WireGoldens {

  private static final String CLAUDE_URL =
      "https://claude.ai/oauth/authorize?code=true&client_id=golden&state=p6claude";
  private static final String CODEX_URL = "https://auth.openai.com/codex/device";
  private static final String CODEX_CODE = "KELM-Y7DXM";
  private static final String AGY_URL =
      "https://accounts.google.com/o/oauth2/auth?access_type=offline&client_id=golden"
          + "&code_challenge=golden&code_challenge_method=S256&redirect_uri=https%3A%2F%2F"
          + "antigravity.google%2Foauth-callback&response_type=code&state=p6agy";

  private P6WireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    var flowSeq = new AtomicInteger();
    var holdReceived = new CountDownLatch(1);
    var releaseHold = new CountDownLatch(1);
    var door =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                return new PtyMessage.Ticket("tkt_golden_p6");
              }

              @Override
              public PtyMessage sessions(String credential) {
                return new PtyMessage.Sessions(List.of(), "");
              }

              @Override
              public GuidedSignInPty.WireStream openSignInStream(String credential)
                  throws IOException {
                return fakePtyStream(
                    (create, host) -> driveScenario(create, host, holdReceived, releaseHold));
              }
            },
            new InetSocketAddress("127.0.0.1", 7070),
            null);

    try (var bench = new ThreadBench(dir);
        var http =
            new ThreadHttp(
                bench, new SailApiServer.PrivateNetwork(Optional.empty(), Optional.of(door)))) {
      Acting.system(
          () ->
              new ProjectStore(bench.stores.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: acme\nagent:\n  type: claude-code\n"
                              + "  install: [claude-code, codex, antigravity]\n")));
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.tomId, bobPin);
      var sam = http.tokenFor("sam");

      // 1. Start Claude Code guided sign-in (201 awaiting_code)
      var claudeStart =
          recordWithPinnedFlow(
              recorder,
              http::send,
              flowSeq,
              "agent-sign-in-start-claude",
              "POST",
              "/v1/agents/claude-code/sign-in",
              sam,
              Map.of());
      var claudeFlowId = claudeStart.get("id").toString();

      // 2. Malformed code missing '#' -> 422 invalid_request (retryable, flow stays alive)
      recorder.record(
          http::send,
          "refusal-agent-sign-in-code-malformed",
          "POST",
          "/v1/agents/claude-code/sign-in/" + claudeFlowId + "/code",
          sam,
          Map.of("code", "missing-hash"));

      // 3. Valid code -> 200 completed
      recorder.record(
          http::send,
          "agent-sign-in-code-completed",
          "POST",
          "/v1/agents/claude-code/sign-in/" + claudeFlowId + "/code",
          sam,
          Map.of("code", "validcode#validstate"));

      // 4. Start second Claude flow and submit refused/invalid OAuth code -> 409 conflict
      var refusedStart =
          YamlUtil.parseMap(
              http.send("POST", "/v1/agents/claude-code/sign-in", sam, Map.of()).body());
      var refusedFlowId = refusedStart.get("id").toString();
      pinFlow(recorder, flowSeq, refusedFlowId);
      recorder.record(
          http::send,
          "refusal-agent-sign-in-code-refused",
          "POST",
          "/v1/agents/claude-code/sign-in/" + refusedFlowId + "/code",
          sam,
          Map.of("code", "badcode#badstate"));

      // 5. Start Codex device-code flow (201 awaiting_browser with user_code), poll GET, cancel
      var codexStart =
          recordWithPinnedFlow(
              recorder,
              http::send,
              flowSeq,
              "agent-sign-in-start-codex",
              "POST",
              "/v1/agents/codex/sign-in",
              sam,
              Map.of());
      var codexFlowId = codexStart.get("id").toString();
      recorder.record(
          http::send,
          "agent-sign-in-status",
          "GET",
          "/v1/agents/codex/sign-in/" + codexFlowId,
          sam,
          null);
      recorder.record(
          http::send,
          "agent-sign-in-cancelled",
          "DELETE",
          "/v1/agents/codex/sign-in/" + codexFlowId,
          sam,
          null);

      // 6. Start Antigravity guided sign-in (201 awaiting_code)
      var agyStart =
          recordWithPinnedFlow(
              recorder,
              http::send,
              flowSeq,
              "agent-sign-in-start-antigravity",
              "POST",
              "/v1/agents/antigravity/sign-in",
              sam,
              Map.of());
      var agyFlowId = agyStart.get("id").toString();
      assertEquals(
          204,
          http.send("DELETE", "/v1/agents/antigravity/sign-in/" + agyFlowId, sam, null)
              .statusCode());

      // 7. Start Claude flow, advance clock past 15-minute expiry -> 409 conflict
      var expiredStart =
          YamlUtil.parseMap(
              http.send("POST", "/v1/agents/claude-code/sign-in", sam, Map.of()).body());
      var expiredFlowId = expiredStart.get("id").toString();
      pinFlow(recorder, flowSeq, expiredFlowId);
      bench.chat.clock.advance(Duration.ofMinutes(16));
      recorder.record(
          http::send,
          "refusal-agent-sign-in-expired",
          "POST",
          "/v1/agents/claude-code/sign-in/" + expiredFlowId + "/code",
          sam,
          Map.of("code", "latecode#latestate"));

      // 8. Concurrent code submission while verification is in flight -> 409 sign_in_busy
      var busyStart =
          YamlUtil.parseMap(
              http.send("POST", "/v1/agents/claude-code/sign-in", sam, Map.of()).body());
      var busyFlowId = busyStart.get("id").toString();
      pinFlow(recorder, flowSeq, busyFlowId);
      var firstSubmit =
          Thread.ofVirtual()
              .start(
                  () -> {
                    try {
                      http.send(
                          "POST",
                          "/v1/agents/claude-code/sign-in/" + busyFlowId + "/code",
                          sam,
                          Map.of("code", "hold#first"));
                    } catch (Exception ignored) {
                      var unused = ignored;
                    }
                  });
      try {
        assertTrue(holdReceived.await(5, TimeUnit.SECONDS));
        recorder.record(
            http::send,
            "refusal-agent-sign-in-code-busy",
            "POST",
            "/v1/agents/claude-code/sign-in/" + busyFlowId + "/code",
            sam,
            Map.of("code", "second#code"));
      } finally {
        releaseHold.countDown();
        firstSubmit.join(5_000);
        assertEquals(false, firstSubmit.isAlive());
      }

      // 9. Code submission where CLI neither accepts nor re-prompts -> 504 sign_in_timed_out
      recordSubmitTimedOut(bench, door, recorder, flowSeq, sam);
    }
  }

  private static void recordSubmitTimedOut(
      ThreadBench bench,
      TerminalTickets door,
      WireGoldensTest.Recorder recorder,
      AtomicInteger flowSeq,
      String token)
      throws Exception {
    try (var shortManager =
            new GuidedSignInManager(
                GuidedSignInPty.live(Optional.of(door), Optional.empty()),
                bench.stores.clock(),
                () -> {},
                GuidedSignInManager.DEFAULT_FLOW_TTL,
                GuidedSignInManager.DEFAULT_RETENTION,
                Duration.ofSeconds(5),
                Duration.ofMillis(60),
                8);
        var client = HttpClient.newHttpClient()) {
      var snap =
          shortManager.start(
              bench.samId,
              token,
              "sam",
              Harnesses.of("claude-code"),
              new ComputerDoors.SignInPlace("acme", "ws-1", 1L, null));
      pinFlow(recorder, flowSeq, snap.id());
      var turns = MessagingRouter.Turns.none(bench.stores);
      var endpoint =
          new GuidedSignInEndpoint(
              bench.stores,
              turns,
              new ComputerEndpoints(bench.stores, turns, Optional.of(door), Optional.empty())
                  .computers(),
              shortManager);
      var server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
      try {
        server.createContext(
            "/",
            exchange ->
                ApiExchange.handle(
                    exchange,
                    () ->
                        endpoint.submitCode(
                            bench.samId,
                            exchange,
                            Map.of("harness", "claude-code", "id", snap.id()))));
        server.start();
        var port = server.getAddress().getPort();
        WireGoldensTest.Sender directSender =
            (method, path, tok, body) -> {
              var req =
                  HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + path))
                      .header("Content-Type", "application/json")
                      .POST(HttpRequest.BodyPublishers.ofString(YamlUtil.dumpJson(body)))
                      .build();
              return client.send(req, HttpResponse.BodyHandlers.ofString());
            };
        recorder.record(
            directSender,
            "refusal-agent-sign-in-code-timed-out",
            "POST",
            "/v1/agents/claude-code/sign-in/" + snap.id() + "/code",
            token,
            Map.of("code", "silent#code"));
        assertEquals(
            GuidedSignInManager.State.AWAITING_CODE,
            shortManager.status(bench.samId, "claude-code", snap.id()).orElseThrow().state());
      } finally {
        server.stop(0);
      }
    }
  }

  private static Map<String, Object> recordWithPinnedFlow(
      WireGoldensTest.Recorder recorder,
      WireGoldensTest.Sender sender,
      AtomicInteger flowSeq,
      String name,
      String method,
      String path,
      String token,
      Map<String, Object> body)
      throws Exception {
    var response = sender.send(method, path, token, body);
    var parsed = YamlUtil.parseMap(response.body());
    pinFlow(recorder, flowSeq, parsed.get("id").toString());
    return recorder.record((m, p, t, b) -> response, name, method, path, token, body);
  }

  private static void pinFlow(
      WireGoldensTest.Recorder recorder, AtomicInteger flowSeq, String realId) {
    var canonical = String.format("sflow_%032d", flowSeq.incrementAndGet());
    recorder.pinId(realId, canonical);
  }

  /**
   * Builds an in-memory duplex {@link GuidedSignInPty.WireStream} speaking real {@link PtyWire}
   * binary frames driven by {@code handler} on a background virtual thread.
   */
  static GuidedSignInPty.WireStream fakePtyStream(BiConsumer<PtyMessage.Create, FakeHost> handler)
      throws IOException {
    var hostToClient = Pipe.open();
    var clientToHost = Pipe.open();
    var server = new FakeHost(clientToHost.source(), hostToClient.sink());
    Thread.ofVirtual()
        .name("sail-fake-pty-sign-in")
        .start(
            () -> {
              try (server) {
                server.write(new PtyMessage.Welcome("golden-boot", PtyMessage.Welcome.HOST_READS));
                var create = (PtyMessage.Create) server.read();
                server.write(new PtyMessage.Ok());
                server.read(); // Attach
                server.write(new PtyMessage.Ok());
                handler.accept(create, server);
              } catch (Exception ignored) {
                var unused = ignored;
              }
            });
    return new GuidedSignInPty.WireStream() {
      @Override
      public ReadableByteChannel in() {
        return hostToClient.source();
      }

      @Override
      public WritableByteChannel out() {
        return clientToHost.sink();
      }

      @Override
      public void close() throws IOException {
        try {
          clientToHost.sink().close();
        } finally {
          hostToClient.source().close();
        }
      }
    };
  }

  private static void driveScenario(
      PtyMessage.Create create,
      FakeHost host,
      CountDownLatch holdReceived,
      CountDownLatch releaseHold) {
    try {
      switch (create.agent().harness()) {
        case "claude-code" -> driveClaude(host, holdReceived, releaseHold);
        case "codex" -> {
          host.output(
              "Follow these steps to sign in with ChatGPT using device code authorization:\r\n\r\n"
                  + "1. Open this link in your browser and sign in to your account\r\n   "
                  + "\u001b[94m"
                  + CODEX_URL
                  + "\u001b[0m\r\n\r\n2. Enter this one-time code \u001b[90m(expires in 15"
                  + " minutes)\u001b[0m\r\n   \u001b[94m"
                  + CODEX_CODE
                  + "\u001b[0m\r\n\r\n");
          var msg = host.read();
          if (msg instanceof PtyMessage.Kill) {
            host.write(new PtyMessage.SessionEnded("killed"));
          }
        }
        case "antigravity" -> {
          host.output(
              "Open this link in a browser to log in with Google:\r\n\r\n  "
                  + AGY_URL
                  + "\r\n\r\nThen paste the authorization code, or the full URL of the page you"
                  + " land on, and press Enter:\r\n");
          var msg = host.read();
          if (msg instanceof PtyMessage.Kill) {
            host.write(new PtyMessage.SessionEnded("killed"));
          }
        }
        default -> host.write(new PtyMessage.SessionEnded("exited(1)"));
      }
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }

  private static void driveClaude(
      FakeHost host, CountDownLatch holdReceived, CountDownLatch releaseHold) throws IOException {
    host.output(
        "Opening browser to sign in…\r\nIf the browser didn't open, visit:\r\n"
            + "\u001b]8;;"
            + CLAUDE_URL
            + "\u0007\u001b[94m"
            + CLAUDE_URL
            + "\u001b[39m\u001b]8;;\u0007\r\n"
            + "Paste code here if prompted > ");
    while (true) {
      var msg = host.read();
      if (msg instanceof PtyMessage.Kill) {
        host.write(new PtyMessage.SessionEnded("killed"));
        return;
      }
      if (msg instanceof PtyMessage.Input(_, var data)) {
        var text = new String(data, StandardCharsets.UTF_8).trim();
        if (!text.contains("#")) {
          host.output(
              text
                  + "\r\r\nThat doesn't look like the full code. Copy all of it, including"
                  + " the # in the middle.\r\nPaste code here if prompted > ");
        } else if (text.startsWith("hold#")) {
          holdReceived.countDown();
          try {
            releaseHold.await(30, TimeUnit.SECONDS);
          } catch (InterruptedException ignored) {
            Thread.currentThread().interrupt();
          }
          host.output(text + "\r\r\nSigning in…\r\nLogin successful.\r\n");
          host.write(new PtyMessage.SessionEnded("exited(0)"));
          return;
        } else if (text.startsWith("silent#")) {
          // Deliberately stay silent until killed so submitCode hits 504 sign_in_timed_out.
        } else if (text.startsWith("valid")) {
          host.output(text + "\r\r\nSigning in…\r\nLogin successful.\r\n");
          host.write(new PtyMessage.SessionEnded("exited(0)"));
          return;
        } else {
          host.output(
              text
                  + "\r\r\nSigning in…\r\nCouldn't log in: That code wasn't accepted. It may"
                  + " be incomplete, expired, already used, or from an earlier sign-in"
                  + " attempt. Sign in again to get a new code.\r\n");
          host.write(new PtyMessage.SessionEnded("exited(1)"));
          return;
        }
      }
    }
  }

  static final class FakeHost implements AutoCloseable {
    private final ReadableByteChannel in;
    private final WritableByteChannel out;
    private long outSeq;

    FakeHost(ReadableByteChannel in, WritableByteChannel out) {
      this.in = in;
      this.out = out;
    }

    PtyMessage read() throws IOException {
      return PtyWire.read(in);
    }

    void write(PtyMessage msg) throws IOException {
      PtyWire.write(out, msg);
    }

    void output(String text) throws IOException {
      write(new PtyMessage.Output(++outSeq, text.getBytes(StandardCharsets.UTF_8)));
    }

    @Override
    public void close() throws IOException {
      try {
        out.close();
      } finally {
        in.close();
      }
    }
  }
}
