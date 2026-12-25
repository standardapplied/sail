/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.TurnStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.Map;

/**
 * Records the K2 (AUTH-1) agent sign-in, {@code agent_auth.changed}, structured {@code
 * agent_signed_out} note, {@code billing_source} on {@code steps}, and {@code POST
 * /v1/agents/{harness}:sign-in-ticket} wire-next goldens for {@link WireGoldensTest}.
 */
final class AgentAuthWireGoldens {

  private static final Duration WAIT = Duration.ofSeconds(10);
  private static final String SIGN_IN_SESSION = "signin-00000001";
  private static final String SIGN_IN_THREAD_SESSION = "signin-00000002";

  private AgentAuthWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String ownerPin, String otherPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench =
            new ThreadBench(
                dir,
                duration -> {
                  throw new InterruptedException("golden flushes words synchronously");
                });
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(bench.samId, ownerPin);
      recorder.pinId(bench.tomId, otherPin);
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");

      Acting.system(
          () ->
              new ProjectStore(bench.stores.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: acme\nagent:\n  type: claude-code\n"
                              + "  install: [claude-code, codex, antigravity]\n")));
      var logins = bench.stores.fdes().logins();
      for (var row : logins.list(bench.samId)) {
        if ("claude-code".equals(row.harness())) {
          logins.remove(bench.samId, Harnesses.of("claude-code"), row.name());
        }
      }
      var personAuth = PersonAuthStore.beside(bench.stores.db().path());
      var claudeCreds =
          personAuth.personDir(bench.samId).resolve(".claude").resolve(".credentials.json");
      Files.createDirectories(claudeCreds.getParent());
      Files.writeString(claudeCreds, "{\"claudeAiOauth\":{\"accessToken\":\"tok\"}}\n");
      logins.store(bench.samId, Harnesses.of("codex"), "default", "api-key", "sk-golden");

      // K2a: GET /v1/company/agents showing subscription, api_key, and signed_out statuses.
      recorder.record(
          http::send, "company-agents-signed-in", "GET", "/v1/company/agents", sam, null);

      // Create a thread with a running shared computer (team-only so no background turn races).
      var created =
          YamlUtil.parseMap(
              http.send(
                      "POST",
                      "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                      sam,
                      Map.of(
                          "client_id",
                          "th-auth-1",
                          "title",
                          "Sign in check",
                          "text",
                          "Check status.",
                          "visibility",
                          "channel",
                          "agent",
                          "none"))
                  .body());
      var threadId = created.get("id").toString();
      bench.share(threadId, "try");

      // K2d: POST /v1/agents/{harness}:sign-in-ticket without thread_id (Configure) and with
      // thread_id.
      recorder.record(
          (method, path, token, body) -> {
            var answered = http.send(method, path, token, body);
            recorder.pinId(
                YamlUtil.parseMap(answered.body()).get("session").toString(), SIGN_IN_SESSION);
            return answered;
          },
          "agent-sign-in-ticket",
          "POST",
          "/v1/agents/claude-code:sign-in-ticket",
          sam,
          Map.of());

      recorder.record(
          (method, path, token, body) -> {
            var answered = http.send(method, path, token, body);
            recorder.pinId(
                YamlUtil.parseMap(answered.body()).get("session").toString(),
                SIGN_IN_THREAD_SESSION);
            return answered;
          },
          "agent-sign-in-ticket-thread",
          "POST",
          "/v1/agents/claude-code:sign-in-ticket",
          sam,
          Map.of("thread_id", threadId));

      recorder.record(
          http::send,
          "refusal-agent-sign-in-not-owner",
          "POST",
          "/v1/agents/claude-code:sign-in-ticket",
          tom,
          Map.of("thread_id", threadId));

      recorder.record(
          http::send,
          "refusal-agent-sign-in-unknown",
          "POST",
          "/v1/agents/unknown-agent:sign-in-ticket",
          sam,
          Map.of());

      try (var live = http.openStream("/v1/stream", sam)) {
        assertEquals("hello", live.nextFrame(WAIT).event());
        assertEquals("live", live.nextFrame(WAIT).event());

        // K2b: personal agent_auth.changed after durable subscription capture.
        AgentAuthStore.recordCaptured(
            bench.stores.db(),
            bench.stores.streamLog(),
            bench.samId,
            "claude-code",
            bench.stores.fdes().logins(),
            personAuth,
            DateTimeUtils.now());
        var authChangedFrame = live.nextFrame(WAIT);
        assertEquals("agent_auth.changed", authChangedFrame.json().get("type"));
        recorder.recordFrame("stream-agent-auth-changed", authChangedFrame);

        // K2c + K2b: turn closing with SignedOut emits structured note + personal
        // agent_auth.changed (signed_in: false).
        http.send("POST", "/v1/threads/" + threadId + "/agents", sam, Map.of("id", "claude-code"));
        assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));
        var chats = new ChatStore(bench.stores.db());
        var turnStore = new TurnStore(bench.stores.db(), bench.stores.streamLog());
        var now = Instant.parse("2026-11-27T09:05:00.000Z");
        var signedOutSession = "chat-auth-signed-out";
        chats.open(
            new ChatStore.Chat(
                signedOutSession,
                bench.samId,
                "acme",
                "try",
                "claude-code",
                "default",
                true,
                null,
                false,
                false,
                0L,
                now,
                null,
                threadId));
        var signedOutSeq =
            chats.append(
                signedOutSession,
                ChatWire.kind(ChatItem.SignedOut.class),
                YamlUtil.dumpJson(ChatWire.fields(new ChatItem.SignedOut())),
                now);
        var openedOut = turnStore.opened(signedOutSession, signedOutSeq, now).orElseThrow();
        assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));
        turnStore.closedTurn(
            openedOut.threadId(),
            openedOut.turn(),
            null,
            signedOutSession,
            signedOutSeq,
            new TurnStore.Usage(0L, 0L, 0.0, 1_000L),
            now.plusSeconds(1));

        var signedOutNote = live.nextFrame(WAIT);
        assertEquals("message.added", signedOutNote.json().get("type"));
        recorder.recordFrame("stream-message-added-signed-out", signedOutNote);

        var signedOutAuth = live.nextFrame(WAIT);
        assertEquals("agent_auth.changed", signedOutAuth.json().get("type"));
        recorder.recordFrame("stream-agent-auth-changed-signed-out", signedOutAuth);
        assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

        // K2f: API-key billed steps message carries billing_source: "api_key" and cost_cents.
        var apiKeySession = "chat-auth-api-key";
        var apiTime = now.plusSeconds(10);
        chats.open(
            new ChatStore.Chat(
                apiKeySession,
                bench.samId,
                "acme",
                "try",
                "codex",
                "default",
                false,
                null,
                false,
                false,
                0L,
                apiTime,
                null,
                threadId));
        var addedCodex =
            http.send("POST", "/v1/threads/" + threadId + "/agents", sam, Map.of("id", "codex"));
        assertEquals(200, addedCodex.statusCode(), addedCodex.body());
        assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));
        var toolSeq =
            chats.append(
                apiKeySession,
                ChatWire.kind(ChatItem.Tool.class),
                YamlUtil.dumpJson(
                    ChatWire.fields(
                        new ChatItem.Tool(
                            null,
                            "call-1",
                            ChatItem.ToolKind.READ,
                            "Read README.md",
                            null,
                            false))),
                apiTime);
        var openedKey = turnStore.opened(apiKeySession, toolSeq, apiTime).orElseThrow();
        assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));
        turnStore.closedTurn(
            openedKey.threadId(),
            openedKey.turn(),
            null,
            apiKeySession,
            toolSeq,
            new TurnStore.Usage(1200L, 350L, 0.41, 12_000L),
            apiTime.plusSeconds(12));

        var apiKeySteps = live.nextFrame(WAIT);
        assertEquals("message.added", apiKeySteps.json().get("type"));
        recorder.recordFrame("stream-message-added-steps-api-key", apiKeySteps);
        assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));
      }
    }
  }
}
