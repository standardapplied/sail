/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.pty.PtyMessage;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

/**
 * The terminal ticket into a channel's template (V5 rule 27): its editor's alone, into the
 * template's place of its project, as the server chooses its session; not another admin's, not
 * while no edit is open or the box runs a verb on it.
 */
class TemplateTicketRouteTest {

  private static final String TICKET = "/terminal:ticket";

  private TemplateHttp http;

  @AfterEach
  void tearDown() {
    http.close();
  }

  @Test
  void onlyTheEditorOfAnOpenIdleEditIsTicketed() throws Exception {
    http = new TemplateHttp("v1", true);

    assertEquals(
        List.of(409, "conflict", "This channel's template has no edit open: Edit opens one."),
        TemplateHttp.refusal(http.post(http.ada, TICKET, null)));
    http.executor.hold();
    http.post(http.ada, ":edit", null);
    assertEquals(
        List.of(409, "conflict", "This edit is being opened."),
        TemplateHttp.refusal(http.post(http.ada, TICKET, null)));
    http.executor.release();
    assertEquals(
        List.of(403, "forbidden", "Only the person editing this template opens its terminal."),
        TemplateHttp.refusal(http.post(http.erin, TICKET, null)));
    assertEquals(List.of(), http.tickets, "the terminal host was asked for none of them");

    http.post(http.erin, ":take-over", Map.of("from", http.ada.id()));
    http.executor.quiesce();
    assertEquals(
        List.of(403, "forbidden", "Only the person editing this template opens its terminal."),
        TemplateHttp.refusal(http.post(http.ada, TICKET, null)),
        "not after a take-over");
    assertEquals(201, http.post(http.erin, TICKET, null).statusCode());
  }

  @Test
  void theEditorsTicketOpensASessionInTheTemplatesPlaceAtTheAnswersCursor() throws Exception {
    http = new TemplateHttp("v1", true);
    http.opened(http.ada);

    var response = http.post(http.ada, TICKET, null);

    assertEquals(201, response.statusCode());
    var ticket = YamlUtil.parseMap(response.body());
    var session = (String) ticket.get("session");
    assertTrue(session.matches("app-[0-9a-f]{8}"), session);
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "ticket",
            "t-1",
            "address",
            "127.0.0.1:7900",
            "expires_at",
            ticket.get("expires_at"),
            "session",
            session,
            "start",
            "open",
            "place",
            Map.of("project", "app", "workspace", "-tmpl")),
        ticket);
    assertEquals(
        Optional.of(Long.toString(http.fixture.stores().streamLog().position())),
        response.headers().firstValue("Seq"));
    assertEquals(List.of(List.of(http.ada.token(), "OPEN", "app", "-tmpl")), http.tickets);
    assertEquals(List.of("open"), http.box.verbs(), "it runs: nothing to start");
  }

  @Test
  void theServerChoosesTheEditorsOwnNewestLiveShellThereThatNoClientHolds() throws Exception {
    http = new TemplateHttp("v1", true);
    http.opened(http.ada);
    http.sessions.addAll(
        List.of(
            shell("held", "ada", "-tmpl", true, 1),
            shell("erins", "erin", "-tmpl", true, 0),
            shell("ended", "ada", "-tmpl", false, 0),
            shell("elsewhere", "ada", "t-1a2b3c4d", true, 0),
            shell("free", "ada", "-tmpl", true, 0)));

    var chosen = YamlUtil.parseMap(http.post(http.ada, TICKET, null).body());
    var named = YamlUtil.parseMap(http.post(http.ada, TICKET, Map.of("session", "held")).body());
    var opened = YamlUtil.parseMap(http.post(http.ada, TICKET, Map.of("open", true)).body());

    assertEquals(List.of("free", "attach"), List.of(chosen.get("session"), chosen.get("start")));
    assertEquals(List.of("held", "attach"), List.of(named.get("session"), named.get("start")));
    assertEquals("open", opened.get("start"));
    assertEquals(
        List.of(
            List.of(http.ada.token(), "ATTACH", "free", ""),
            List.of(http.ada.token(), "ATTACH", "held", ""),
            List.of(http.ada.token(), "OPEN", "app", "-tmpl")),
        http.tickets);
    assertEquals(
        List.of(404, "not_found"),
        TemplateHttp.refusal(http.post(http.ada, TICKET, Map.of("session", "erins"))).subList(0, 2),
        "a session that is not theirs there is none to them");
  }

  @Test
  void aServerThatOffersNoTerminalSaysSoToTheEditor() throws Exception {
    http = new TemplateHttp("v1", false);
    http.opened(http.ada);

    assertEquals(
        List.of(
            404,
            "terminal_not_offered",
            "This runner offers no terminal over the network; ask an admin."),
        TemplateHttp.refusal(http.post(http.ada, TICKET, null)));
  }

  private static PtyMessage.SessionInfo shell(
      String name, String opener, String workspace, boolean live, int attached) {
    return new PtyMessage.SessionInfo(
        name,
        "i-" + name,
        live,
        attached,
        null,
        null,
        List.of("bash"),
        "app",
        workspace,
        opener,
        1,
        null,
        PtyMessage.Agent.NONE);
  }
}
