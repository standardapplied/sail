/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.RunnerStore;
import java.net.InetSocketAddress;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Records Section P (P2, P3, P4) {@code wire-next/} goldens for {@link WireGoldensTest}:
 *
 * <ul>
 *   <li>P2: {@code thread-created-paused-default-agent.json}
 *   <li>P3: {@code agent-sign-in-ticket-reattach.json}, {@code
 *       refusal-agent-sign-in-session-gone.json}, {@code refusal-agent-sign-in-personal-mac.json},
 *       {@code refusal-agent-sign-in-no-computer.json}
 *   <li>P4: {@code company-agents-harness-auth.json}, {@code
 *       channel-members-company-agent-auth.json}
 * </ul>
 */
final class P2ToP4WireGoldens {

  private static final Instant START = Instant.parse("2026-11-11T09:00:00.656Z");
  private static final String LIVE_SIGN_IN = "signin-deadbeef";
  private static final String GONE_SIGN_IN = "signin-00000000";

  private P2ToP4WireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    recordP2AndNoComputer(recorder, adaPin, bobPin);
    recordP3AndP4OnDisk(dir, recorder, adaPin, bobPin);
  }

  private static void recordP2AndNoComputer(
      WireGoldensTest.Recorder recorder, String adaPin, String bobPin) throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");

      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-p2", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          fixture
              .send(
                  "POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", bob.id()))
              .statusCode());

      var routineId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/routines",
                          ada.token(),
                          Map.of(
                              "slug",
                              "deal-chief",
                              "name",
                              "Deal Chief",
                              "trigger_kind",
                              "schedule",
                              "schedule_cron",
                              "0 9 * * 1-5",
                              "timezone",
                              "UTC",
                              "channel_id",
                              chId,
                              "agent",
                              "claude-code",
                              "prompt",
                              "Track open deals.",
                              "thread_mode",
                              "reuse_thread"))
                      .body())
              .get("id")
              .toString();

      // P2 golden: set default_agent to the enabled Company Agent, pause it, then start a thread
      // without naming an agent -> 201 Created with no agent attached.
      assertEquals(
          200,
          fixture
              .send(
                  "PATCH", "/v1/channels/" + chId, ada.token(), Map.of("default_agent", routineId))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/routines/" + routineId, ada.token(), Map.of("enabled", false))
              .statusCode());
      recorder.record(
          fixture::send,
          "thread-created-paused-default-agent",
          "POST",
          "/v1/channels/" + chId + "/threads",
          ada.token(),
          Map.of(
              "client_id",
              "th-p2-paused-default",
              "title",
              "Morning triage",
              "text",
              "Reviewing queue while agent is paused.",
              "visibility",
              "channel"));

      // P3 golden: NoComputers (remote-only control plane) 409 refusal words.
      recorder.record(
          fixture::send,
          "refusal-agent-sign-in-no-computer",
          "POST",
          "/v1/agents/claude-code:sign-in-ticket",
          ada.token(),
          Map.of());
    }
  }

  private static void recordP3AndP4OnDisk(
      Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin) throws Exception {
    Files.createDirectories(dir);
    var sessions = new AtomicReference<List<PtyMessage.SessionInfo>>(List.of());
    var door =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                return new PtyMessage.Ticket("tkt_golden_p3_" + action.wire());
              }

              @Override
              public PtyMessage sessions(String credential) {
                return new PtyMessage.Sessions(sessions.get(), "");
              }
            },
            new InetSocketAddress("127.0.0.1", 7070),
            null);

    try (var bench = new ThreadBench(dir);
        var http =
            new ThreadHttp(
                bench, new SailApiServer.PrivateNetwork(Optional.empty(), Optional.of(door)))) {
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.tomId, bobPin);
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");

      // P4: harness-run Company Agent owned by Bob/Tom (signed out of claude-code) while Ada/Sam
      // holds an API key -> caller signed_in=true (api_key) + owner needs_sign_in_by=<bob>,
      // alongside a Helios Company Agent that omits signed_in/auth_source/needs_sign_in_by.
      bench
          .stores
          .fdes()
          .logins()
          .store(bench.samId, Harnesses.of("claude-code"), "default", "api-key", "sk-p4-golden");
      assertEquals(
          201,
          http.send(
                  "POST",
                  "/v1/routines",
                  tom,
                  Map.of(
                      "slug",
                      "deal-chief",
                      "name",
                      "Deal Chief",
                      "trigger_kind",
                      "schedule",
                      "schedule_cron",
                      "0 9 * * 1-5",
                      "timezone",
                      "UTC",
                      "channel_id",
                      bench.acmeChannel.id(),
                      "agent",
                      "claude-code",
                      "prompt",
                      "Track open deals.",
                      "thread_mode",
                      "reuse_thread"))
              .statusCode());
      var heliosBody = new LinkedHashMap<String, Object>();
      heliosBody.put("slug", "helios-scout");
      heliosBody.put("name", "Helios Scout");
      heliosBody.put("trigger_kind", "manual");
      heliosBody.put("thread_mode", "new_thread");
      heliosBody.put("channel_id", bench.acmeChannel.id());
      heliosBody.put("agent", "claude-code");
      heliosBody.put("runtime_kind", "helios");
      heliosBody.put("model", "anthropic:claude-sonnet-4-6");
      heliosBody.put("prompt", "Summarize metrics.");
      assertEquals(201, http.send("POST", "/v1/routines", tom, heliosBody).statusCode());

      var soloChannelId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "ch-p4-solo", "name", "p4-ops"))
                      .body())
              .get("id")
              .toString();
      var cosBody = new LinkedHashMap<String, Object>();
      cosBody.put("slug", "chief-of-staff");
      cosBody.put("name", "Chief of Staff");
      cosBody.put(
          "description",
          "Weekday morning operational briefing covering open tasks, pending approvals, and active"
              + " threads.");
      cosBody.put("trigger_kind", "schedule");
      cosBody.put("schedule_cron", "0 8 * * 1-5");
      cosBody.put("timezone", "UTC");
      cosBody.put("channel_id", soloChannelId);
      cosBody.put("agent", "claude-code");
      cosBody.put(
          "prompt",
          "Review open tasks, pending approvals, and recent channel activity. Post a concise"
              + " morning briefing highlighting blockers, priorities, and recommended next steps.");
      cosBody.put("thread_mode", "new_thread");
      assertEquals(201, http.send("POST", "/v1/routines", sam, cosBody).statusCode());

      recorder.record(
          http::send, "company-agents-harness-auth", "GET", "/v1/company/agents", sam, null);
      recorder.record(
          http::send,
          "channel-members-company-agent-auth",
          "GET",
          "/v1/channels/" + soloChannelId + "/members",
          sam,
          null);

      sessions.set(
          List.of(
              new PtyMessage.SessionInfo(
                  LIVE_SIGN_IN,
                  "inst-p3-signin",
                  true,
                  0,
                  "",
                  "",
                  List.of("claude", "auth", "login"),
                  "acme",
                  "try",
                  "sam",
                  START.toEpochMilli(),
                  "",
                  PtyMessage.Agent.signIn("claude-code"))));

      // P3 golden: reattaching to the caller's live sign-in session returns start="attach".
      recorder.record(
          http::send,
          "agent-sign-in-ticket-reattach",
          "POST",
          "/v1/agents/claude-code:sign-in-ticket",
          sam,
          Map.of("session", LIVE_SIGN_IN));

      // P3 golden: reattaching to a gone sign-in session returns 404 not_found.
      recorder.record(
          http::send,
          "refusal-agent-sign-in-session-gone",
          "POST",
          "/v1/agents/claude-code:sign-in-ticket",
          sam,
          Map.of("session", GONE_SIGN_IN));

      // P3 golden: personal_mac thread returns 409 conflict with the exact Mac-local message.
      var macThreadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-p3-mac",
                              "title",
                              "Mac work",
                              "text",
                              "Running on Mac.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      var macRunner =
          bench
              .stores
              .runners()
              .enroll("ada-mac", RunnerStore.Kind.PERSONAL_MAC, bench.samId, 2, bench.samId)
              .value()
              .runner();
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_computers"
                  + " (thread_id, project, workspace, state, since, shared, runner_id)"
                  + " VALUES (?, 'acme', 'ws-mac', 'running', ?, 0, ?)",
              macThreadId,
              DateTimeUtils.now(),
              macRunner.id());
      recorder.record(
          http::send,
          "refusal-agent-sign-in-personal-mac",
          "POST",
          "/v1/agents/claude-code:sign-in-ticket",
          sam,
          Map.of("thread_id", macThreadId));
    }
  }
}
