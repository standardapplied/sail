/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.commands.SessionClient;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.runner.RunnerClient;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerStreamMux;
import ai.singlr.sail.runner.RunnerTunnelDoor;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.TokenStore;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.channels.Channels;
import java.nio.channels.Pipe;
import java.nio.channels.ReadableByteChannel;
import java.nio.channels.WritableByteChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BiConsumer;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end and unit tests for P6 server-driven guided agent sign-in ({@code POST/GET/DELETE
 * /v1/agents/{harness}/sign-in}, {@link GuidedSignInParser}, {@link GuidedSignInPty}, {@link
 * GuidedSignInManager}, {@link GuidedSignInEndpoint}, local + remote {@code cloud_incus}).
 */
class GuidedSignInApiTest {

  private static final Instant START = Instant.parse("2026-12-24T12:00:00Z");

  @Test
  void parserExtractsAllowlistedUrlsDeviceCodesPromptsAndSanitizedErrors() {
    var claudeHosts = Harnesses.of("claude-code").signIn().hosts();
    assertTrue(claudeHosts.contains("claude.ai"));
    assertTrue(claudeHosts.contains("claude.com"));
    assertTrue(claudeHosts.contains("platform.claude.com"));

    // Rejects blank, spoofed host, non-https, userinfo, port, control chars, half-written lines
    assertEquals("", GuidedSignInParser.stripAnsi(null));
    assertEquals("", GuidedSignInParser.stripAnsi(""));
    assertTrue(GuidedSignInUrls.extract(null, claudeHosts).isEmpty());
    assertTrue(GuidedSignInUrls.extract("hello", List.of()).isEmpty());
    assertTrue(GuidedSignInUrls.extract("https://claude.ai/a", claudeHosts).isEmpty());
    assertTrue(
        GuidedSignInUrls.extract(
                "https://evil.example/login\nhttp://claude.ai/oauth\n"
                    + "https://claude.ai@evil.example/x\nhttps://claude.ai:8443/x\n"
                    + "\u001b]8;;https://evil.example/osc\u0007bad\u001b]8;;\u0007\n",
                claudeHosts)
            .isEmpty());
    assertFalse(GuidedSignInUrls.isAllowedHttps(null, claudeHosts));
    assertFalse(GuidedSignInUrls.isAllowedHttps("https://claude.ai/a\u0007b", claudeHosts));
    assertFalse(GuidedSignInUrls.isAllowedHttps("https://[bad-uri", claudeHosts));
    assertFalse(GuidedSignInUrls.isAllowedHttps("https:///no-host", claudeHosts));

    // OSC 8 extraction (Claude 2.1.339) + plain URL with trailing sentence punctuation
    var osc8 =
        "If the browser didn't open, visit:\r\n"
            + "\u001b]8;;https://claude.ai/oauth/authorize?z-abc\u0007"
            + "\u001b[94mhttps://claude.ai/oauth/authorize?z-abc\u001b[39m"
            + "\u001b]8;;\u0007\r\nPaste code here if prompted > ";
    assertEquals(
        Optional.of("https://claude.ai/oauth/authorize?z-abc"),
        GuidedSignInUrls.extract(osc8, claudeHosts));
    assertTrue(GuidedSignInParser.hasCodePrompt(osc8));
    assertFalse(GuidedSignInParser.hasCodePrompt(null));
    assertFalse(GuidedSignInParser.hasCodePrompt("no prompt here"));

    var plainPunct = "Visit (https://claude.com/cai/oauth/authorize?code=true)!\n";
    assertEquals(
        Optional.of("https://claude.com/cai/oauth/authorize?code=true"),
        GuidedSignInUrls.extract(plainPunct, claudeHosts));
    assertEquals(
        Optional.of("https://claude.com/foo_(bar)"),
        GuidedSignInUrls.extract("https://claude.com/foo_(bar).\n", claudeHosts));

    // Antigravity 704-char Google OAuth URL
    var agyHosts = Harnesses.of("antigravity").signIn().hosts();
    var googleUrl = "https://accounts.google.com/o/oauth2/auth?state=" + "a".repeat(650);
    var agyOut =
        "Open this link:\r\n\r\n  "
            + googleUrl
            + "\r\n\r\nThen paste the authorization code, or the full URL, and press Enter:\r\n";
    assertEquals(Optional.of(googleUrl), GuidedSignInUrls.extract(agyOut, agyHosts));
    assertTrue(GuidedSignInParser.hasCodePrompt(agyOut));

    // Codex device code extraction (ignores digits-only / pre-URL strings)
    var codexHosts = Harnesses.of("codex").signIn().hosts();
    var codexOut =
        "2026-12\r\nABCD-1234\r\n1. Open\r\n   \u001b[94mhttps://auth.openai.com/codex/device"
            + "\u001b[0m\r\n\r\n2. Code\r\n   1234-5678\r\n   \u001b[94mKELM-Y7DXM\u001b[0m\r\n";
    assertEquals(
        Optional.of("https://auth.openai.com/codex/device"),
        GuidedSignInUrls.extract(codexOut, codexHosts));
    assertEquals(
        Optional.of("KELM-Y7DXM"),
        GuidedSignInParser.extractDeviceCode(codexOut, "https://auth.openai.com/codex/device"));
    assertTrue(GuidedSignInParser.extractDeviceCode(null, "https://x").isEmpty());
    assertTrue(GuidedSignInParser.extractDeviceCode("no newline", "https://x").isEmpty());
    assertTrue(GuidedSignInParser.extractDeviceCode("other\n", "https://x").isEmpty());
    assertTrue(
        GuidedSignInParser.extractDeviceCode(
                "https://auth.openai.com/codex/device\nno code\n",
                "https://auth.openai.com/codex/device")
            .isEmpty());

    // Re-prompt ignores prompt words inside echoed submitted code on first line
    assertFalse(GuidedSignInParser.hasRepromptAfterEcho("paste code here"));
    assertFalse(GuidedSignInParser.hasRepromptAfterEcho("paste code here\r\nSigning in…"));
    assertTrue(
        GuidedSignInParser.hasRepromptAfterEcho(
            "bad\r\nThat doesn't look right.\r\nPaste code here if prompted > "));

    // Error extraction strips echoed/wrapped secret, skips noise, clips long lines, falls back
    var secret = "https://antigravity.google/oauth-callback?code=4/0AbcdEfGhIjKlMnOpQrStUvWxYz#xyz";
    var errOut =
        secret.substring(0, 40)
            + "\r\n"
            + secret.substring(40)
            + "\r\nwrapped prefix: "
            + secret.substring(0, 20)
            + "\r\nwrapped tail: "
            + secret.substring(secret.length() - 20)
            + "\r\nSigning in…\r\nOpening browser\r\nFollow these steps\r\n"
            + secret
            + " echoed again\r\nPaste code here > \r\n"
            + "Invalid grant: "
            + "x".repeat(300)
            + "\r\n";
    var extracted = GuidedSignInParser.extractError(errOut, Set.of(secret, ""), "fallback");
    assertFalse(extracted.contains("AbcdEfGh"));
    assertFalse(extracted.contains("MnOpQrSt"));
    assertTrue(extracted.startsWith("Invalid grant:"));
    assertTrue(extracted.endsWith("…"));
    assertEquals(
        "fallback", GuidedSignInParser.extractError("Signing in...\n", Set.of(), "fallback"));
    assertEquals(
        "fallback", GuidedSignInParser.extractError(secret + "\n", Set.of(secret), "fallback"));

    // Latest allowlisted URL wins over earlier banner/changelog link; BiDi/C1 rejected in URLs
    assertEquals(
        Optional.of("https://claude.ai/oauth/authorize?state=real"),
        GuidedSignInUrls.extract(
            "Changelog: https://claude.com/changelog\n"
                + "Visit: https://claude.ai/oauth/authorize?state=real\n",
            claudeHosts));
    assertFalse(GuidedSignInUrls.isAllowedHttps("https://claude.ai/a\u009Bb", claudeHosts));
    assertFalse(GuidedSignInUrls.isAllowedHttps("https://claude.ai/a\u202Eb", claudeHosts));
    assertTrue(GuidedSignInUrls.hasDisallowedControl("a\u2028b"));
    assertTrue(GuidedSignInUrls.hasDisallowedControl("a\u2029b"));
    assertTrue(GuidedSignInUrls.hasDisallowedControl("a\u0085b"));
    assertTrue(GuidedSignInUrls.hasDisallowedControl("a\u009Bb"));
    assertTrue(GuidedSignInUrls.hasDisallowedControl("a\tb"));

    // Codex ignores ONE-TIME / USER-CODE standalone words and works even if URL isn't literal in
    // text
    assertEquals(
        Optional.of("KELM-Y7DXM"),
        GuidedSignInParser.extractDeviceCode(
            "ONE-TIME\nUSER-CODE\nKELM-Y7DXM\n", "https://auth.openai.com/codex/device"));
  }

  @Test
  void guidedSignInCoversClaudeAntigravityCodexLifecycleValidationAndIsolation(@TempDir Path dir)
      throws Exception {
    var scenario = new AtomicReference<BiConsumer<PtyMessage.Create, P6WireGoldens.FakeHost>>();
    var killed = new AtomicBoolean();
    var receivedCodes = new LinkedBlockingQueue<String>();
    var codexDoneGate = new CountDownLatch(1);
    var door =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                return new PtyMessage.Ticket("tkt_p6_test");
              }

              @Override
              public PtyMessage sessions(String credential) {
                return new PtyMessage.Sessions(List.of(), "");
              }

              @Override
              public GuidedSignInPty.WireStream openSignInStream(String credential)
                  throws IOException {
                return P6WireGoldens.fakePtyStream(scenario.get());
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
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var viewer = bench.chat.fdes.add("vic", "Vic", "vic@example.com", "viewer");
      var viewerTok =
          new TokenStore(bench.chat.db).create("v-tok", "viewer", viewer.id(), null).token();

      // GET /v1/company/agents advertises sign_in_flow per harness
      var companyAgentsRes = http.send("GET", "/v1/company/agents", sam, null);
      assertEquals(200, companyAgentsRes.statusCode());
      @SuppressWarnings("unchecked")
      var agentsList =
          (List<Map<String, Object>>) YamlUtil.parseMap(companyAgentsRes.body()).get("agents");
      var byHarness =
          agentsList.stream()
              .collect(
                  java.util.stream.Collectors.toMap(
                      a -> a.get("harness").toString(), a -> a.get("sign_in_flow").toString()));
      assertEquals("paste_code", byHarness.get("claude-code"));
      assertEquals("device_code", byHarness.get("codex"));

      // Viewer read-only token refused 403 on write routes; unknown harness -> 404; bad query/body
      // -> 422
      assertEquals(
          403,
          http.send("POST", "/v1/agents/claude-code/sign-in", viewerTok, Map.of()).statusCode());
      assertEquals(
          403,
          http.send(
                  "POST",
                  "/v1/agents/claude-code/sign-in/sflow_abc/code",
                  viewerTok,
                  Map.of("code", "abc"))
              .statusCode());
      assertEquals(
          403,
          http.send("DELETE", "/v1/agents/claude-code/sign-in/sflow_abc", viewerTok, null)
              .statusCode());
      assertEquals(
          404, http.send("POST", "/v1/agents/unknown/sign-in", sam, Map.of()).statusCode());
      assertEquals(
          404, http.send("GET", "/v1/agents/unknown/sign-in/sflow_1", sam, null).statusCode());
      assertEquals(
          404,
          http.send("POST", "/v1/agents/unknown/sign-in/sflow_1/code", sam, Map.of("code", "x"))
              .statusCode());
      assertEquals(
          404, http.send("DELETE", "/v1/agents/unknown/sign-in/sflow_1", sam, null).statusCode());
      assertEquals(
          422,
          http.send("POST", "/v1/agents/claude-code/sign-in?bad=1", sam, Map.of()).statusCode());
      assertEquals(
          422,
          http.send("POST", "/v1/agents/claude-code/sign-in", sam, Map.of("extra", 1))
              .statusCode());
      assertEquals(
          422,
          http.send("POST", "/v1/agents/claude-code/sign-in", sam, Map.of("thread_id", "not-uuid"))
              .statusCode());

      // Code input validation: C0, C1, Unicode line seps, BiDi, internal tab, blank, non-string,
      // > 4096 chars rejected 422
      for (Object bad :
          List.of(
              "",
              "   ",
              "abc\ndef",
              "abc\rdef",
              "abc\u0003def",
              "abc\u007f",
              "abc\tdef",
              "abc\u0085def",
              "abc\u009Bdef",
              "abc\u009Ddef",
              "abc\u2028def",
              "abc\u2029def",
              "abc\u202Edef",
              "x".repeat(4097),
              123)) {
        var r =
            http.send(
                "POST", "/v1/agents/claude-code/sign-in/sflow_none/code", sam, Map.of("code", bad));
        assertEquals(422, r.statusCode(), "expected 422 for code=" + bad);
      }
      assertEquals(
          422,
          http.send("POST", "/v1/agents/claude-code/sign-in/sflow_none/code", sam, Map.of())
              .statusCode());

      // 1. Claude Code flow: retryable malformed (422) -> valid code (200) -> idempotent 200
      var personAuth = PersonAuthStore.beside(bench.stores.db().path());
      scenario.set(
          (create, host) -> {
            try {
              assertEquals("claude-code", create.agent().harness());
              assertTrue(create.agent().signIn());
              host.output(
                  "If the browser didn't open, visit:\r\n"
                      + "\u001b]8;;https://claude.ai/oauth/authorize?state=ok\u0007"
                      + "https://claude.ai/oauth/authorize?state=ok\u001b]8;;\u0007\r\n"
                      + "Paste code here if prompted > ");
              while (true) {
                var msg = host.read();
                if (msg instanceof PtyMessage.Kill) {
                  killed.set(true);
                  host.write(new PtyMessage.SessionEnded("killed"));
                  return;
                }
                if (msg instanceof PtyMessage.Input(_, var data)) {
                  var pasted = new String(data, StandardCharsets.UTF_8).trim();
                  receivedCodes.add(pasted);
                  if (!pasted.contains("#")) {
                    host.output(
                        pasted
                            + "\r\r\nThat doesn't look like the full code.\r\nPaste code here > ");
                  } else {
                    // Simulate PtyHostAccess.beforeSessionEnded capturing subscription credentials
                    var credFile =
                        personAuth.personDir(bench.samId).resolve(".claude/.credentials.json");
                    Files.createDirectories(credFile.getParent());
                    Files.writeString(credFile, "{\"oauth\":\"ok\"}");
                    AgentAuthStore.recordCaptured(
                        bench.stores.db(),
                        bench.stores.streamLog(),
                        bench.samId,
                        "claude-code",
                        bench.stores.fdes().logins(),
                        personAuth,
                        DateTimeUtils.now());
                    host.write(new PtyMessage.SessionEnded("exited(0)"));
                    return;
                  }
                }
              }
            } catch (IOException ignored) {
              var unused = ignored;
            }
          });

      var started = http.send("POST", "/v1/agents/claude-code/sign-in", sam, Map.of());
      assertEquals(201, started.statusCode());
      var startBody = YamlUtil.parseMap(started.body());
      var flowId = startBody.get("id").toString();
      assertEquals("awaiting_code", startBody.get("state"));
      assertEquals("https://claude.ai/oauth/authorize?state=ok", startBody.get("url"));
      assertEquals(Boolean.TRUE, startBody.get("code_required"));
      assertNotNull(startBody.get("code_hint"));
      assertNotNull(startBody.get("expires_at"));

      // Cross-person and cross-harness isolation -> 404
      assertEquals(
          404,
          http.send("GET", "/v1/agents/claude-code/sign-in/" + flowId, tom, null).statusCode());
      assertEquals(
          404,
          http.send(
                  "POST",
                  "/v1/agents/claude-code/sign-in/" + flowId + "/code",
                  tom,
                  Map.of("code", "a#b"))
              .statusCode());
      assertEquals(
          404,
          http.send("DELETE", "/v1/agents/claude-code/sign-in/" + flowId, tom, null).statusCode());
      assertEquals(
          404, http.send("GET", "/v1/agents/codex/sign-in/" + flowId, sam, null).statusCode());

      // Retryable malformed code -> 422, flow stays awaiting_code
      var badRes =
          http.send(
              "POST",
              "/v1/agents/claude-code/sign-in/" + flowId + "/code",
              sam,
              Map.of("code", "\tbadcode \t"));
      assertEquals(422, badRes.statusCode());
      assertEquals("badcode", receivedCodes.poll(2, TimeUnit.SECONDS));
      assertTrue(badRes.body().contains("That doesn't look like the full code."));

      // Valid code -> 200 completed (with agent_auth.changed already recorded before return!)
      var okRes =
          http.send(
              "POST",
              "/v1/agents/claude-code/sign-in/" + flowId + "/code",
              sam,
              Map.of("code", "good#state"));
      assertEquals(200, okRes.statusCode());
      assertEquals("completed", YamlUtil.parseMap(okRes.body()).get("state"));
      assertEquals("good#state", receivedCodes.poll(2, TimeUnit.SECONDS));

      // Multi-batch external relay drain (catches >batchSize external agent_auth.changed rows)
      var externalLog = new ai.singlr.sail.store.StreamLog(bench.stores.db(), (ev, aud) -> {});
      var externalBefore = bench.stores.streamLog().position();
      var codexCred = personAuth.personDir(bench.samId).resolve(".codex/auth.json");
      Files.createDirectories(codexCred.getParent());
      Files.writeString(codexCred, "{\"ok\":true}");
      AgentAuthStore.recordCaptured(
          bench.stores.db(),
          externalLog,
          bench.samId,
          "claude-code",
          bench.stores.fdes().logins(),
          personAuth,
          DateTimeUtils.now());
      AgentAuthStore.recordCaptured(
          bench.stores.db(),
          externalLog,
          bench.samId,
          "codex",
          bench.stores.fdes().logins(),
          personAuth,
          DateTimeUtils.now());
      GuidedSignInEndpoint.drainExternalRelay(bench.hub, bench.stores.streamLog(), 1);
      assertEquals(externalBefore + 2, bench.stores.streamLog().position());
      // Exhaustion guard when batchSize == 0 (never loops forever)
      GuidedSignInEndpoint.drainExternalRelay(bench.hub, bench.stores.streamLog(), 0);

      // Idempotent second submit -> 200 completed
      var idempotent =
          http.send(
              "POST",
              "/v1/agents/claude-code/sign-in/" + flowId + "/code",
              sam,
              Map.of("code", "good#state"));
      assertEquals(200, idempotent.statusCode());
      assertEquals("completed", YamlUtil.parseMap(idempotent.body()).get("state"));

      // 2. Codex device-code flow: awaiting_browser -> /code refused 409 -> background completion
      // -> GET completed
      scenario.set(
          (create, host) -> {
            try {
              host.output(
                  "1. Open https://auth.openai.com/codex/device\r\n"
                      + "2. Enter one-time code\r\n   ABCD-9876\r\n");
              codexDoneGate.await(5, TimeUnit.SECONDS);
              var authStore = PersonAuthStore.beside(bench.stores.db().path());
              var codexAuth =
                  Files.createDirectories(authStore.personDir(bench.samId).resolve(".codex"))
                      .resolve("auth.json");
              Files.writeString(codexAuth, "{\"token\":\"codex-p6\"}");
              AgentAuthStore.recordCaptured(
                  bench.stores.db(),
                  bench.stores.streamLog(),
                  bench.samId,
                  "codex",
                  bench.stores.fdes().logins(),
                  authStore,
                  bench.stores.clock().instant());
              host.write(new PtyMessage.SessionEnded("exited(0)"));
            } catch (Exception ignored) {
              var unused = ignored;
            }
          });
      var codexStart = http.send("POST", "/v1/agents/codex/sign-in", sam, Map.of());
      assertEquals(201, codexStart.statusCode());
      var codexBody = YamlUtil.parseMap(codexStart.body());
      var codexId = codexBody.get("id").toString();
      assertEquals("awaiting_browser", codexBody.get("state"));
      assertEquals("ABCD-9876", codexBody.get("user_code"));
      assertEquals(Boolean.FALSE, codexBody.get("code_required"));
      assertNotNull(codexBody.get("hint"));

      var codexCodeRefused =
          http.send(
              "POST",
              "/v1/agents/codex/sign-in/" + codexId + "/code",
              sam,
              Map.of("code", "anything"));
      assertEquals(409, codexCodeRefused.statusCode());
      assertTrue(codexCodeRefused.body().contains("does not take a code"));

      codexDoneGate.countDown();
      String codexState = "";
      for (var i = 0; i < 40 && !"completed".equals(codexState); i++) {
        var poll = http.send("GET", "/v1/agents/codex/sign-in/" + codexId, sam, null);
        assertEquals(200, poll.statusCode());
        codexState = YamlUtil.parseMap(poll.body()).get("state").toString();
        if (!"completed".equals(codexState)) {
          Thread.sleep(25);
        }
      }
      assertEquals("completed", codexState);

      // 3. Supersede active flow + cancel + personal_mac refusal + thread owner refusal
      var firstKilled = new CountDownLatch(1);
      scenario.set(
          (create, host) -> {
            try {
              host.output(
                  "https://accounts.google.com/o/oauth2/auth?state=1\r\n"
                      + "Paste the authorization code and press Enter:\r\n");
              if (host.read() instanceof PtyMessage.Kill) {
                firstKilled.countDown();
                host.write(new PtyMessage.SessionEnded("killed"));
              }
            } catch (IOException ignored) {
              var unused = ignored;
            }
          });
      var firstAgy =
          YamlUtil.parseMap(
                  http.send("POST", "/v1/agents/antigravity/sign-in", sam, Map.of()).body())
              .get("id")
              .toString();
      var secondAgy =
          YamlUtil.parseMap(
                  http.send("POST", "/v1/agents/antigravity/sign-in", sam, Map.of()).body())
              .get("id")
              .toString();
      assertTrue(firstKilled.await(2, TimeUnit.SECONDS));
      assertEquals(
          404,
          http.send("GET", "/v1/agents/antigravity/sign-in/" + firstAgy, sam, null).statusCode());
      assertEquals(
          204,
          http.send("DELETE", "/v1/agents/antigravity/sign-in/" + secondAgy, sam, null)
              .statusCode());
      assertEquals(
          404,
          http.send("DELETE", "/v1/agents/antigravity/sign-in/" + secondAgy, sam, null)
              .statusCode());

      // Already-signed-in immediate exited(0) -> 200 completed on start
      scenario.set(
          (create, host) -> {
            try {
              host.write(new PtyMessage.SessionEnded("exited(0)"));
            } catch (IOException ignored) {
              var unused = ignored;
            }
          });
      var already = http.send("POST", "/v1/agents/claude-code/sign-in", sam, Map.of());
      assertEquals(200, already.statusCode());
      assertEquals("completed", YamlUtil.parseMap(already.body()).get("state"));

      // Harness not installed exited(127) -> 409 harness_not_installed
      scenario.set(
          (create, host) -> {
            try {
              host.output("Claude Code is not installed in this workspace.\r\n");
              host.write(new PtyMessage.SessionEnded("exited(127)"));
            } catch (IOException ignored) {
              var unused = ignored;
            }
          });
      var missing = http.send("POST", "/v1/agents/claude-code/sign-in", sam, Map.of());
      assertEquals(409, missing.statusCode());
      assertTrue(missing.body().contains("harness_not_installed"));

      // Refused OAuth code -> 409 conflict, GET status reports failed + error
      scenario.set(
          (create, host) -> {
            try {
              host.output("https://claude.ai/oauth/authorize?state=fail\r\nPaste code here > ");
              if (host.read() instanceof PtyMessage.Input) {
                host.output("bad#code\r\nCouldn't log in: rejected.\r\n");
                host.write(new PtyMessage.SessionEnded("exited(1)"));
              }
            } catch (IOException ignored) {
              var unused = ignored;
            }
          });
      var failId =
          YamlUtil.parseMap(
                  http.send("POST", "/v1/agents/claude-code/sign-in", sam, Map.of()).body())
              .get("id")
              .toString();
      assertEquals(
          409,
          http.send(
                  "POST",
                  "/v1/agents/claude-code/sign-in/" + failId + "/code",
                  sam,
                  Map.of("code", "bad#code"))
              .statusCode());
      var failedStatus = http.send("GET", "/v1/agents/claude-code/sign-in/" + failId, sam, null);
      assertEquals(200, failedStatus.statusCode());
      var failedMap = YamlUtil.parseMap(failedStatus.body());
      assertEquals("failed", failedMap.get("state"));
      assertTrue(failedMap.get("error").toString().contains("rejected"));
      assertEquals(
          409,
          http.send(
                  "POST",
                  "/v1/agents/claude-code/sign-in/" + failId + "/code",
                  sam,
                  Map.of("code", "retry#code"))
              .statusCode());

      // Thread owner check + personal_mac refusal
      var samThread =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-p6-owner",
                              "title",
                              "P6 thread",
                              "text",
                              "hi",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          403,
          http.send("POST", "/v1/agents/claude-code/sign-in", tom, Map.of("thread_id", samThread))
              .statusCode());
      var macRunner =
          bench
              .stores
              .runners()
              .enroll("sam-mac", RunnerStore.Kind.PERSONAL_MAC, bench.samId, 2, bench.samId)
              .value()
              .runner();
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_computers"
                  + " (thread_id, project, workspace, state, since, shared, runner_id)"
                  + " VALUES (?, 'acme', 'mac-ws', 'running', ?, 0, ?)",
              samThread,
              DateTimeUtils.now(),
              macRunner.id());
      var macRefusal =
          http.send("POST", "/v1/agents/claude-code/sign-in", sam, Map.of("thread_id", samThread));
      assertEquals(409, macRefusal.statusCode());
      assertTrue(macRefusal.body().contains("locally on your Mac"));
    }
  }

  @Test
  void guidedSignInOnRemoteCloudIncusAndNoComputersAndEdgeCases(@TempDir Path dir)
      throws Exception {
    // 1. NoComputers control plane -> 409 SIGN_IN_UNAVAILABLE
    var clock = new ManualClock(START, Duration.ofHours(1));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var res = fixture.send("POST", "/v1/agents/claude-code/sign-in", ada.token(), Map.of());
      assertEquals(409, res.statusCode());
      assertTrue(res.body().contains(NoComputers.SIGN_IN_UNAVAILABLE));
    }

    // 2. Remote cloud_incus via real RunnerTunnelDoor + RunnerClient +
    // RemoteTerminalRelay.openDirectStream
    try (var bench = new ThreadBench(Files.createDirectories(dir.resolve("remote")))) {
      var enrolled =
          bench
              .stores
              .runners()
              .enroll("cloud-p6", RunnerStore.Kind.CLOUD_INCUS, null, 8, bench.samId)
              .value();
      var runnerId = enrolled.runner().id();
      var registry = new RunnerRegistry((id, ev) -> {}, (id, fr) -> {}, id -> {});
      var doorServer =
          new RunnerTunnelDoor(
              new InetSocketAddress("127.0.0.1", 0),
              bench.stores.runners(),
              registry,
              Duration.ofSeconds(15),
              Duration.ofSeconds(60),
              Duration.ofSeconds(10),
              8,
              bench.stores.clock());
      doorServer.start();
      var relay =
          new RemoteTerminalRelay(registry, new InetSocketAddress("127.0.0.1", doorServer.port()));
      var workerMuxRef = new AtomicReference<RunnerStreamMux>();
      var config =
          new RunnerClient.Config(
              URI.create("ws://127.0.0.1:" + doorServer.port() + "/v1/runner/connect"),
              enrolled.token(),
              "cloud_incus",
              "linux",
              "amd64",
              Map.of(),
              Duration.ofSeconds(30),
              Duration.ofSeconds(30));
      try (var client =
          new RunnerClient(
              config,
              (method, params) -> Map.of("ok", true),
              frame -> workerMuxRef.get().onFrame(frame),
              () -> 0)) {
        workerMuxRef.set(
            new RunnerStreamMux(
                false,
                client::sendBinary,
                (header, stream) ->
                    Thread.ofVirtual()
                        .start(
                            () -> {
                              try (stream) {
                                var in = Channels.newChannel(stream.inputStream());
                                var out = Channels.newChannel(stream.outputStream());
                                PtyWire.write(
                                    out,
                                    new PtyMessage.Welcome(
                                        "remote-boot", PtyMessage.Welcome.HOST_READS));
                                var create = (PtyMessage.Create) PtyWire.read(in);
                                assertEquals("codex", create.agent().harness());
                                PtyWire.write(out, new PtyMessage.Ok());
                                PtyWire.read(in); // Attach
                                PtyWire.write(out, new PtyMessage.Ok());
                                PtyWire.write(
                                    out,
                                    new PtyMessage.Output(
                                        1,
                                        ("1. https://auth.openai.com/codex/device\r\n"
                                                + "2. Enter one-time code\r\n"
                                                + "   ZZZZ-1111\r\n")
                                            .getBytes(StandardCharsets.UTF_8)));
                                var kill = PtyWire.read(in);
                                if (kill instanceof PtyMessage.Kill) {
                                  PtyWire.write(out, new PtyMessage.SessionEnded("killed"));
                                }
                              } catch (IOException ignored) {
                                var unused = ignored;
                              }
                            })));
        client.startAsync();
        var deadline = System.nanoTime() + Duration.ofSeconds(5).toNanos();
        while (!registry.isOnline(runnerId) && System.nanoTime() < deadline) {
          Thread.sleep(10);
        }
        assertTrue(registry.isOnline(runnerId));

        var livePty = GuidedSignInPty.live(Optional.empty(), Optional.of(relay));
        var remoteTarget = new ComputerDoors.SignInPlace("acme", "ws-1", 1L, runnerId);
        try (var manager =
            new GuidedSignInManager(
                livePty,
                clock,
                () -> {},
                Duration.ofMinutes(15),
                Duration.ofMinutes(5),
                Duration.ofSeconds(5),
                Duration.ofSeconds(5),
                8)) {
          var snap = manager.start("fde_1", "tok", "ada", Harnesses.of("codex"), remoteTarget);
          assertEquals(GuidedSignInManager.State.AWAITING_BROWSER, snap.state());
          assertEquals("ZZZZ-1111", snap.userCode());
          assertTrue(manager.cancel("fde_1", "codex", snap.id()));
        }
        registry.disconnect(runnerId, "test done");
        assertThrows(
            IOException.class, () -> livePty.open(remoteTarget, "tok", "ada", "signin-1", "codex"));
        assertThrows(
            IOException.class,
            () ->
                GuidedSignInPty.live(Optional.empty(), Optional.empty())
                    .open(remoteTarget, "tok", "ada", "signin-1", "codex"));
        assertThrows(
            IOException.class,
            () ->
                GuidedSignInPty.live(Optional.empty(), Optional.empty())
                    .open(
                        new ComputerDoors.SignInPlace("acme", "ws", 1L, null),
                        "tok",
                        "ada",
                        "s",
                        "codex"));
      } finally {
        doorServer.close();
      }
    }
    assertThrows(
        IOException.class,
        () -> SessionClient.openSignInStream(dir.resolve("missing.sock"), "   "));
    assertThrows(
        IOException.class, () -> SessionClient.openSignInStream(dir.resolve("missing.sock"), null));

    // 3. Manager & endpoint unit edge cases
    verifyManagerEdgeCases(clock);
  }

  private static void verifyManagerEdgeCases(ManualClock clock) throws Exception {
    // TerminalTickets.Host default methods + GuidedSignInPty.live closing stream on failure
    TerminalTickets.Host minimalHost = (cred, act, target, ws) -> new PtyMessage.Ticket("t");
    assertThrows(IOException.class, () -> minimalHost.sessions("c"));
    assertThrows(IOException.class, () -> minimalHost.openSignInStream("c"));
    var closedOnErr = new AtomicBoolean();
    var failingDoor =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(String c, PtyMessage.TicketAction a, String t, String w) {
                return new PtyMessage.Ticket("t");
              }

              @Override
              public GuidedSignInPty.WireStream openSignInStream(String credential)
                  throws IOException {
                var raw = streamWith(out -> PtyWire.write(out, new PtyMessage.Err("bad")));
                return new GuidedSignInPty.WireStream() {
                  @Override
                  public ReadableByteChannel in() {
                    return raw.in();
                  }

                  @Override
                  public WritableByteChannel out() {
                    return raw.out();
                  }

                  @Override
                  public void close() throws IOException {
                    closedOnErr.set(true);
                    raw.close();
                  }
                };
              }
            },
            new InetSocketAddress("127.0.0.1", 7070));
    assertThrows(
        IOException.class,
        () ->
            GuidedSignInPty.live(Optional.of(failingDoor), Optional.empty())
                .open(
                    new ComputerDoors.SignInPlace("p", "w", 1L, null),
                    "cred",
                    "sam",
                    "signin-1",
                    "claude-code"));
    assertTrue(closedOnErr.get());

    // GuidedSignInEndpoint outcome mapping & terminal-only harness refusal
    var busyEx =
        assertThrows(
            ApiException.class,
            () ->
                GuidedSignInEndpoint.mapSubmitOutcome(
                    new GuidedSignInManager.SubmitOutcome.Busy(), 1));
    assertEquals(ErrorCode.SIGN_IN_BUSY, busyEx.failure().errorCode());
    assertEquals(409, busyEx.status());
    var timedOutEx =
        assertThrows(
            ApiException.class,
            () ->
                GuidedSignInEndpoint.mapSubmitOutcome(
                    new GuidedSignInManager.SubmitOutcome.TimedOut("slow"), 1));
    assertEquals(ErrorCode.SIGN_IN_TIMED_OUT, timedOutEx.failure().errorCode());
    assertEquals(504, timedOutEx.status());
    assertThrows(
        ai.singlr.sail.store.MessagingConflictException.class,
        () ->
            GuidedSignInEndpoint.requireGuided(
                "Term Only", "term-only", ai.singlr.sail.harness.SignIn.Flow.TERMINAL));

    // Bad Welcome / Ok replies on SailPt10Session
    try (var errWelcome =
        streamWith(
            out -> {
              PtyWire.write(out, new PtyMessage.Err("denied"));
            })) {
      assertThrows(
          IOException.class,
          () ->
              GuidedSignInPty.SailPt10Session.createAndAttach(
                  errWelcome,
                  new ComputerDoors.SignInPlace("p", "w", 1L, null),
                  "s",
                  "claude-code"));
    }

    try (var weirdWelcome =
        streamWith(
            out -> {
              PtyWire.write(out, new PtyMessage.Ok());
            })) {
      assertThrows(
          IOException.class,
          () ->
              GuidedSignInPty.SailPt10Session.createAndAttach(
                  weirdWelcome,
                  new ComputerDoors.SignInPlace("p", "w", 1L, null),
                  "s",
                  "claude-code"));
    }

    try (var errCreate =
        streamWith(
            out -> {
              PtyWire.write(out, new PtyMessage.Welcome("b", List.of()));
              PtyWire.write(out, new PtyMessage.Err("create refused"));
            })) {
      assertThrows(
          IOException.class,
          () ->
              GuidedSignInPty.SailPt10Session.createAndAttach(
                  errCreate,
                  new ComputerDoors.SignInPlace("p", "w", 1L, null),
                  "s",
                  "claude-code"));
    }

    try (var weirdCreate =
        streamWith(
            out -> {
              PtyWire.write(out, new PtyMessage.Welcome("b", List.of()));
              PtyWire.write(out, new PtyMessage.Welcome("b", List.of()));
            })) {
      assertThrows(
          IOException.class,
          () ->
              GuidedSignInPty.SailPt10Session.createAndAttach(
                  weirdCreate,
                  new ComputerDoors.SignInPlace("p", "w", 1L, null),
                  "s",
                  "claude-code"));
    }

    // Busy submit + submit timeout + exited(124) + PTY Err + retention prune
    var nextQueue = new AtomicReference<BlockingQueue<PtyMessage>>();
    var sendFails = new AtomicBoolean();
    GuidedSignInPty fakePty =
        (target, cred, handle, sess, harness) -> {
          var q = nextQueue.get();
          return new GuidedSignInPty.Session() {
            @Override
            public PtyMessage read() throws IOException {
              try {
                var m = q.take();
                if (m instanceof PtyMessage.Detach) {
                  throw new IOException("eof");
                }
                return m;
              } catch (InterruptedException e) {
                throw new IOException("interrupted", e);
              }
            }

            @Override
            public void sendInput(long seq, byte[] data) throws IOException {
              if (sendFails.get()) {
                throw new IOException("broken pipe");
              }
            }

            @Override
            public void kill() {}

            @Override
            public void close() {
              q.offer(new PtyMessage.Detach());
            }
          };
        };

    var place = new ComputerDoors.SignInPlace("acme", "ws", 1L, null);
    try (var mgr =
        new GuidedSignInManager(
            fakePty,
            clock,
            () -> {},
            Duration.ofMinutes(15),
            Duration.ofMinutes(5),
            Duration.ofMillis(120),
            Duration.ofMillis(120),
            1)) {
      // pty.open IOException -> 503
      try (var brokenMgr =
          new GuidedSignInManager(
              (t, c, h, s, har) -> {
                throw new IOException("socket down");
              },
              clock,
              () -> {},
              Duration.ofMinutes(15),
              Duration.ofMinutes(5),
              Duration.ofMillis(120),
              Duration.ofMillis(120),
              2)) {
        var openEx =
            assertThrows(
                ApiException.class,
                () -> brokenMgr.start("p1", "c", "h", Harnesses.of("claude-code"), place));
        assertEquals(503, openEx.failure().code());
      }

      // Start timeout -> 503
      nextQueue.set(new LinkedBlockingQueue<>());
      var timeoutEx =
          assertThrows(
              ApiException.class,
              () -> mgr.start("p1", "c", "h", Harnesses.of("claude-code"), place));
      assertEquals(503, timeoutEx.failure().code());

      // Start fails on PTY Err
      nextQueue.set(new LinkedBlockingQueue<>(List.of(new PtyMessage.Err("boom"))));
      var errEx =
          assertThrows(
              ApiException.class,
              () -> mgr.start("p1", "c", "h", Harnesses.of("claude-code"), place));
      assertEquals(503, errEx.failure().code());

      // Start fails on IOException EOF
      nextQueue.set(new LinkedBlockingQueue<>(List.of(new PtyMessage.Detach())));
      var eofEx =
          assertThrows(
              ApiException.class,
              () -> mgr.start("p1", "c", "h", Harnesses.of("claude-code"), place));
      assertEquals(503, eofEx.failure().code());

      // Start fails on exited(124) -> 409 expired
      nextQueue.set(new LinkedBlockingQueue<>(List.of(new PtyMessage.SessionEnded("exited(124)"))));
      var expEx =
          assertThrows(
              ApiException.class,
              () -> mgr.start("p1", "c", "h", Harnesses.of("claude-code"), place));
      assertEquals(409, expEx.failure().code());

      // Start succeeds -> MAX_FLOWS=1 blocks second person with 429 -> interrupt returns TimedOut
      // -> concurrent submit gets Busy -> sendInput IOException -> Terminal -> retention prune
      var liveQ =
          new LinkedBlockingQueue<PtyMessage>(
              List.of(
                  new PtyMessage.Output(
                      1,
                      "https://claude.ai/oauth/authorize?s=1\nPaste code here > "
                          .getBytes(StandardCharsets.UTF_8))));
      nextQueue.set(liveQ);
      var snap = mgr.start("p1", "c", "h", Harnesses.of("claude-code"), place);
      var capEx =
          assertThrows(
              ApiException.class,
              () -> mgr.start("p2", "c", "h", Harnesses.of("claude-code"), place));
      assertEquals(429, capEx.failure().code());

      sendFails.set(true);
      var broken = mgr.submitCode("p1", "claude-code", snap.id(), "a#b").orElseThrow();
      assertTrue(broken instanceof GuidedSignInManager.SubmitOutcome.Terminal);

      // Concurrent submit gets Busy, interrupting a waiting submit hits InterruptedException ->
      // TimedOut, and expiring past TTL kills the PTY (deterministic 5s timeout + latch)
      var sendEntered = new CountDownLatch(1);
      var busyKilled = new AtomicBoolean();
      var busyClock = new ManualClock(START, Duration.ofHours(1));
      var busyQ =
          new LinkedBlockingQueue<PtyMessage>(
              List.of(
                  new PtyMessage.Output(
                      1,
                      "https://claude.ai/oauth/authorize?s=busy\nPaste code here > "
                          .getBytes(StandardCharsets.UTF_8))));
      try (var busyMgr =
          new GuidedSignInManager(
              (t, c, h, s, har) ->
                  new GuidedSignInPty.Session() {
                    @Override
                    public PtyMessage read() throws IOException {
                      try {
                        var m = busyQ.take();
                        if (m instanceof PtyMessage.Detach) {
                          throw new IOException("eof");
                        }
                        return m;
                      } catch (InterruptedException e) {
                        throw new IOException("interrupted", e);
                      }
                    }

                    @Override
                    public void sendInput(long seq, byte[] data) {
                      sendEntered.countDown();
                    }

                    @Override
                    public void kill() {
                      busyKilled.set(true);
                      busyQ.offer(new PtyMessage.Detach());
                    }

                    @Override
                    public void close() {
                      busyQ.offer(new PtyMessage.Detach());
                    }
                  },
              busyClock,
              () -> {},
              Duration.ofMinutes(15),
              Duration.ofMinutes(5),
              Duration.ofSeconds(5),
              Duration.ofSeconds(5),
              2)) {
        var busySnap = busyMgr.start("p1", "c", "h", Harnesses.of("claude-code"), place);
        var firstOutcome = new AtomicReference<GuidedSignInManager.SubmitOutcome>();
        var firstSubmit =
            Thread.ofVirtual()
                .start(
                    () ->
                        firstOutcome.set(
                            busyMgr
                                .submitCode("p1", "claude-code", busySnap.id(), "a#b")
                                .orElseThrow()));
        assertTrue(sendEntered.await(5, TimeUnit.SECONDS));
        var busy = busyMgr.submitCode("p1", "claude-code", busySnap.id(), "c#d").orElseThrow();
        assertTrue(busy instanceof GuidedSignInManager.SubmitOutcome.Busy);
        var waitDeadline = System.nanoTime() + Duration.ofSeconds(5).toNanos();
        while (firstSubmit.getState() != Thread.State.TIMED_WAITING
            && System.nanoTime() < waitDeadline) {
          Thread.yield();
        }
        firstSubmit.interrupt();
        firstSubmit.join(5_000);
        assertTrue(firstOutcome.get() instanceof GuidedSignInManager.SubmitOutcome.TimedOut);

        busyClock.advance(Duration.ofMinutes(16));
        assertEquals(
            GuidedSignInManager.State.EXPIRED,
            busyMgr.status("p1", "claude-code", busySnap.id()).orElseThrow().state());
        assertTrue(busyKilled.get());
      }

      // Failed flow retained until retention elapses, then pruned -> empty
      assertEquals(
          GuidedSignInManager.State.FAILED,
          mgr.status("p1", "claude-code", snap.id()).orElseThrow().state());
      // Retained terminal flows never block a new active flow under maxFlows=1 (no DoS!)
      // Also test >64 KiB rolling buffer, split multi-byte UTF-8, and secret scrubbing after
      // timeout!
      sendFails.set(false);
      var bigQ = new LinkedBlockingQueue<PtyMessage>();
      bigQ.add(
          new PtyMessage.Output(
              1, ("noise ".repeat(12_000) + "\n").getBytes(StandardCharsets.UTF_8)));
      // Split 3-byte UTF-8 ellipsis '…' (E2 80 A6) across two Output frames
      bigQ.add(new PtyMessage.Output(2, new byte[] {'S', 'i', 'g', 'n', (byte) 0xE2, (byte) 0x80}));
      bigQ.add(
          new PtyMessage.Output(
              3,
              concat(
                  new byte[] {(byte) 0xA6, '\n'},
                  "https://claude.ai/oauth/authorize?s=big\nPaste code here > "
                      .getBytes(StandardCharsets.UTF_8))));
      nextQueue.set(bigQ);
      var bigSnap = mgr.start("p2", "c", "h", Harnesses.of("claude-code"), place);
      assertEquals("https://claude.ai/oauth/authorize?s=big", bigSnap.url());
      // Submit code that times out, then CLI echoes secret and exits 1 -> secret MUST NOT leak!
      var secretCode = "very-secret-code-1234567890#state9876543210";
      var timedOut = mgr.submitCode("p2", "claude-code", bigSnap.id(), secretCode).orElseThrow();
      assertTrue(timedOut instanceof GuidedSignInManager.SubmitOutcome.TimedOut);
      bigQ.add(new PtyMessage.Output(4, (secretCode + "\r\n").getBytes(StandardCharsets.UTF_8)));
      bigQ.add(new PtyMessage.SessionEnded("exited(1)"));
      for (var i = 0; i < 200; i++) {
        if (mgr.status("p2", "claude-code", bigSnap.id()).orElseThrow().state()
            == GuidedSignInManager.State.FAILED) {
          break;
        }
        Thread.sleep(10);
      }
      var postTimeoutErr = mgr.status("p2", "claude-code", bigSnap.id()).orElseThrow().error();
      assertFalse(postTimeoutErr.contains("very-secret-code"));
      assertFalse(postTimeoutErr.contains("state9876543210"));

      // Trigger retained terminal eviction (> maxFlows * 2 = 2) with quick terminal flows
      nextQueue.set(new LinkedBlockingQueue<>(List.of(new PtyMessage.SessionEnded("exited(0)"))));
      var completedSnap = mgr.start("p3", "c", "h", Harnesses.of("claude-code"), place);
      assertEquals(GuidedSignInManager.State.COMPLETED, completedSnap.state());
      nextQueue.set(new LinkedBlockingQueue<>(List.of(new PtyMessage.SessionEnded("exited(0)"))));
      mgr.start("p4", "c", "h", Harnesses.of("claude-code"), place);

      clock.advance(Duration.ofMinutes(6));
      assertTrue(mgr.status("p1", "claude-code", snap.id()).isEmpty());
      assertNull(snap.error());

      // Mid-submit expiry kills the live PTY session and returns Terminal(EXPIRED_MESSAGE)
      var midExpKilled = new AtomicBoolean();
      var midExpQ =
          new LinkedBlockingQueue<PtyMessage>(
              List.of(
                  new PtyMessage.Output(
                      1,
                      "https://claude.ai/oauth/authorize?s=mid\nPaste code here > "
                          .getBytes(StandardCharsets.UTF_8))));
      try (var midMgr =
          new GuidedSignInManager(
              (t, c, h, s, har) ->
                  new GuidedSignInPty.Session() {
                    @Override
                    public PtyMessage read() throws IOException {
                      try {
                        var m = midExpQ.take();
                        if (m instanceof PtyMessage.Detach) {
                          throw new IOException("eof");
                        }
                        return m;
                      } catch (InterruptedException e) {
                        throw new IOException("interrupted", e);
                      }
                    }

                    @Override
                    public void sendInput(long seq, byte[] data) {
                      clock.advance(Duration.ofMinutes(16));
                    }

                    @Override
                    public void kill() {
                      midExpKilled.set(true);
                      midExpQ.offer(new PtyMessage.Detach());
                    }

                    @Override
                    public void close() {
                      midExpQ.offer(new PtyMessage.Detach());
                    }
                  },
              clock,
              () -> {
                throw new RuntimeException("transient relay failure");
              },
              Duration.ofMinutes(15),
              Duration.ofMinutes(5),
              Duration.ofMillis(500),
              Duration.ofMillis(500),
              2)) {
        var midSnap = midMgr.start("p1", "c", "h", Harnesses.of("claude-code"), place);
        var midOutcome = midMgr.submitCode("p1", "claude-code", midSnap.id(), "a#b").orElseThrow();
        assertTrue(midOutcome instanceof GuidedSignInManager.SubmitOutcome.Terminal);
        assertTrue(midExpKilled.get(), "mid-submit expiry must kill live PTY session");
      }

      // Uncaught RuntimeException in onCompleted still transitions to COMPLETED; sendInput
      // IOException racing exited(0) still returns Completed (zero sleep race via readerDone latch)
      var okReaderDone = new CountDownLatch(1);
      var okQ =
          new LinkedBlockingQueue<PtyMessage>(
              List.of(
                  new PtyMessage.Output(
                      1,
                      "https://claude.ai/oauth/authorize?s=ok2\nPaste code here > "
                          .getBytes(StandardCharsets.UTF_8))));
      try (var okMgr =
          new GuidedSignInManager(
              (t, c, h, s, har) ->
                  new GuidedSignInPty.Session() {
                    @Override
                    public PtyMessage read() throws IOException {
                      try {
                        var m = okQ.take();
                        if (m instanceof PtyMessage.Detach) {
                          throw new IOException("eof");
                        }
                        return m;
                      } catch (InterruptedException e) {
                        throw new IOException("interrupted", e);
                      }
                    }

                    @Override
                    public void sendInput(long seq, byte[] data) throws IOException {
                      okQ.offer(new PtyMessage.SessionEnded("exited(0)"));
                      try {
                        assertTrue(okReaderDone.await(5, TimeUnit.SECONDS));
                      } catch (InterruptedException ignored) {
                        Thread.currentThread().interrupt();
                      }
                      throw new IOException("closed after exit");
                    }

                    @Override
                    public void kill() {}

                    @Override
                    public void close() {
                      okReaderDone.countDown();
                      okQ.offer(new PtyMessage.Detach());
                    }
                  },
              clock,
              () -> {
                throw new RuntimeException("relay hiccup");
              },
              Duration.ofMinutes(15),
              Duration.ofMinutes(5),
              Duration.ofSeconds(5),
              Duration.ofSeconds(5),
              2)) {
        var okSnap = okMgr.start("p1", "c", "h", Harnesses.of("claude-code"), place);
        var okOutcome = okMgr.submitCode("p1", "claude-code", okSnap.id(), "ok#1").orElseThrow();
        assertTrue(okOutcome instanceof GuidedSignInManager.SubmitOutcome.Completed);
      }

      // Session whose kill() and close() throw IOException and emits exited(0) or killed after
      // cancel -> deterministic reader completion via closeCount latch; never resurrects or
      // overwrites cancel state!
      for (var lateReason : List.of("exited(0)", "killed")) {
        var closeCount = new CountDownLatch(2);
        var throwingQ =
            new LinkedBlockingQueue<PtyMessage>(
                List.of(
                    new PtyMessage.Output(
                        1,
                        "https://claude.ai/oauth/authorize?s=3\nPaste code here > "
                            .getBytes(StandardCharsets.UTF_8))));
        try (var throwMgr =
            new GuidedSignInManager(
                (t, c, h, s, har) ->
                    new GuidedSignInPty.Session() {
                      @Override
                      public PtyMessage read() throws IOException {
                        try {
                          var m = throwingQ.take();
                          if (m instanceof PtyMessage.Detach) {
                            throw new IOException("eof");
                          }
                          return m;
                        } catch (InterruptedException e) {
                          throw new IOException("interrupted", e);
                        }
                      }

                      @Override
                      public void sendInput(long seq, byte[] data) {}

                      @Override
                      public void kill() throws IOException {
                        throwingQ.offer(new PtyMessage.SessionEnded(lateReason));
                        throw new IOException("kill failed");
                      }

                      @Override
                      public void close() throws IOException {
                        closeCount.countDown();
                        throw new IOException("close failed");
                      }
                    },
                clock,
                () -> {},
                Duration.ofMinutes(15),
                Duration.ofMinutes(5),
                Duration.ofSeconds(5),
                Duration.ofSeconds(5),
                2)) {
          var s3 = throwMgr.start("p1", "c", "h", Harnesses.of("claude-code"), place);
          assertTrue(throwMgr.cancel("p1", "claude-code", s3.id()));
          assertTrue(
              closeCount.await(5, TimeUnit.SECONDS),
              "reader must deterministically process late SessionEnded(" + lateReason + ")");
        }
      }
    }
  }

  private static byte[] concat(byte[] a, byte[] b) {
    var out = new byte[a.length + b.length];
    System.arraycopy(a, 0, out, 0, a.length);
    System.arraycopy(b, 0, out, a.length, b.length);
    return out;
  }

  private static GuidedSignInPty.WireStream streamWith(ThrowingWriter writer) throws IOException {
    var pipe = Pipe.open();
    var outPipe = Pipe.open();
    Thread.ofVirtual()
        .start(
            () -> {
              try (var sink = pipe.sink()) {
                writer.write(sink);
              } catch (IOException ignored) {
                var unused = ignored;
              }
            });
    return new GuidedSignInPty.WireStream() {
      @Override
      public ReadableByteChannel in() {
        return pipe.source();
      }

      @Override
      public WritableByteChannel out() {
        return outPipe.sink();
      }

      @Override
      public void close() throws IOException {
        pipe.source().close();
        outPipe.sink().close();
        outPipe.source().close();
      }
    };
  }

  @FunctionalInterface
  private interface ThrowingWriter {
    void write(WritableByteChannel out) throws IOException;
  }
}
