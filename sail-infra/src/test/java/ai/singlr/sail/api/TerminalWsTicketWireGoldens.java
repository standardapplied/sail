/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ProjectStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Records {@code wire-next/} ticket golden examples carrying {@code ws_url} from a server behind an
 * {@code https://} origin (M5.1): {@code POST /v1/terminal/tickets}, thread terminal, thread files,
 * channel environment template terminal, and agent sign-in tickets.
 */
final class TerminalWsTicketWireGoldens {

  private static final String WS_URL = "wss://sa.sail.standardapplied.com/v1/terminal/ws";
  private static final String TEMPLATE_SESSION = "app-ws010203";
  private static final String SIGN_IN_SESSION = "signin-ws010203";

  private TerminalWsTicketWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String ownerPin, String otherPin)
      throws Exception {
    Files.createDirectories(dir);

    // 1. Direct terminal ticket, thread terminal ticket, thread files ticket, and sign-in ticket.
    try (var bench =
            new ThreadBench(
                dir,
                duration -> {
                  throw new InterruptedException("golden flushes words synchronously");
                });
        var http = new ThreadHttp(bench, TurnWireGoldens.door(WS_URL))) {
      recorder.pinId(bench.samId, ownerPin);
      recorder.pinId(bench.tomId, otherPin);
      var sam = http.tokenFor("sam");

      Acting.system(
          () ->
              new ProjectStore(bench.stores.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: acme\nagent:\n  type: claude-code\n"
                              + "  install: [claude-code, codex]\n")));

      var created =
          YamlUtil.parseMap(
              http.send(
                      "POST",
                      "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                      sam,
                      Map.of(
                          "client_id",
                          "th-ws-1",
                          "title",
                          "WebSocket terminal check",
                          "text",
                          "Open terminal over ws_url.",
                          "visibility",
                          "channel",
                          "agent",
                          "none"))
                  .body());
      var threadId = created.get("id").toString();
      bench.share(threadId, "try");

      var hostTicket =
          recorder.record(
              http::send,
              "terminal-ticket-ws",
              "POST",
              "/v1/terminal/tickets",
              sam,
              Map.of("action", "open", "project", "acme", "workspace", "try"));
      assertEquals(WS_URL, hostTicket.get("ws_url"));

      var threadTerminal =
          recorder.record(
              http::send,
              "thread-terminal-ticket-ws",
              "POST",
              "/v1/threads/" + threadId + "/terminal:ticket",
              sam,
              Map.of());
      assertEquals(WS_URL, threadTerminal.get("ws_url"));

      var threadFiles =
          recorder.record(
              http::send,
              "thread-files-ticket-ws",
              "POST",
              "/v1/threads/" + threadId + "/files:ticket",
              sam,
              Map.of());
      assertEquals(WS_URL, threadFiles.get("ws_url"));

      var signIn =
          recorder.record(
              (method, path, token, body) -> {
                var answered = http.send(method, path, token, body);
                assertEquals(201, answered.statusCode(), answered.body());
                recorder.pinId(
                    YamlUtil.parseMap(answered.body()).get("session").toString(), SIGN_IN_SESSION);
                return answered;
              },
              "agent-sign-in-ticket-ws",
              "POST",
              "/v1/agents/claude-code:sign-in-ticket",
              sam,
              Map.of());
      assertEquals(WS_URL, signIn.get("ws_url"));
    }

    // 2. Channel environment template terminal ticket with ws_url.
    var environments = new AtomicReference<Environments>();
    var box = new FakeTemplates(DateTimeUtils.clock);
    try (var fixture =
        MessagingServerFixture.start(
            DateTimeUtils.clock,
            TurnWireGoldens.door(WS_URL),
            stores -> {
              environments.set(
                  new Environments(
                      stores,
                      new EnvironmentTemplates(box.reader()),
                      new EnvironmentSizes(definition -> List.of()),
                      box,
                      Runnable::run,
                      id -> {}));
              return environments.get();
            })) {
      fixture.skipDefaultRoutineSeed();
      var admin = fixture.addPinnedPerson(ownerPin, "erin", "Erin", "admin");
      Acting.system(
          () ->
              new ProjectStore(fixture.stores().db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: app\nagent:\n  type: claude-code\n  install: [claude-code]\n")));
      var channel =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          admin.token(),
                          Map.of("client_id", "ch-ws-tpl", "name", "ws-template"))
                      .body())
              .get("id")
              .toString();
      fixture.link(channel, "app");
      box.hold(fixture.stores().environments().definition("app").orElseThrow(), "v1");
      environments.get().pass();
      var editResp =
          fixture.send(
              "POST",
              "/v1/channels/" + channel + "/environment/template:edit",
              admin.token(),
              null);
      assertEquals(202, editResp.statusCode(), editResp.body());

      var templateTicket =
          recorder.record(
              (method, path, token, body) -> {
                var answered = fixture.send(method, path, token, body);
                assertEquals(201, answered.statusCode(), answered.body());
                recorder.pinId(
                    YamlUtil.parseMap(answered.body()).get("session").toString(), TEMPLATE_SESSION);
                return answered;
              },
              "environment-template-terminal-ticket-ws",
              "POST",
              "/v1/channels/" + channel + "/environment/template/terminal:ticket",
              admin.token(),
              Map.of());
      assertEquals(WS_URL, templateTicket.get("ws_url"));
    }
  }
}
