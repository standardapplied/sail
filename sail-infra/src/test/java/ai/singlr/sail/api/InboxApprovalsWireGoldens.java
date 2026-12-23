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
import ai.singlr.sail.mainloop.ApprovalPolicy;
import ai.singlr.sail.mainloop.CompanyActionScope;
import ai.singlr.sail.mainloop.CompanyStores;
import ai.singlr.sail.mainloop.SailCompanyActions;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Records the K3 (Slice 3: Inbox approvals and proactive agents) {@code wire-next/} goldens for
 * {@link WireGoldensTest}: eager desk thread with {@code thread.routine} (K3h), structured {@code
 * approval} on {@code inbox_item} and {@code ask} + {@code routine_woke} note (K3a/K3f), {@code
 * edited_text} and {@code allow_always} answers + {@code /v1/routines/{id}/grants} (K3c/K3d),
 * {@code spawn_plan} approval (K3b), {@code agent_paused} inbox item (K3e), and {@code noop}/{@code
 * skipped_precheck} run statuses (K3g).
 */
final class InboxApprovalsWireGoldens {

  private InboxApprovalsWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench =
            new ThreadBench(
                dir,
                duration -> {
                  throw new InterruptedException("golden flushes words synchronously");
                });
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.tomId, bobPin);
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var now = DateTimeUtils.now();

      Acting.system(
          () ->
              new ProjectStore(bench.stores.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: acme\nagent:\n  type: claude-code\n"
                              + "  install: [claude-code, codex]\n")));
      var opsCh = bench.acmeChannel.id();
      var salesCh =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "ch-k3-sales", "name", "sales"))
                      .body())
              .get("id")
              .toString();
      http.send("POST", "/v1/channels/" + salesCh + "/members", sam, Map.of("id", bench.tomId));

      // K3h: reuse_thread routine eagerly creates its desk thread carrying thread.routine.
      var routineResp =
          http.send(
              "POST",
              "/v1/routines",
              sam,
              Map.of(
                  "slug",
                  "deal-chief",
                  "name",
                  "Chief of Staff",
                  "trigger_kind",
                  "schedule",
                  "schedule_cron",
                  "30 8 * * 1-5",
                  "timezone",
                  "UTC",
                  "channel_id",
                  opsCh,
                  "agent",
                  "claude-code",
                  "prompt",
                  "Review deals and summarize updates.",
                  "thread_mode",
                  "reuse_thread",
                  "approval_policy",
                  "ask_outbound"));
      assertEquals(201, routineResp.statusCode(), routineResp.body());
      var routineBody = YamlUtil.parseMap(routineResp.body());
      var routineId = routineBody.get("id").toString();
      var deskThreadId = routineBody.get("thread_id").toString();

      recorder.record(
          http::send, "routine-desk-thread", "GET", "/v1/threads/" + deskThreadId, sam, null);

      var targetThreadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + salesCh + "/threads",
                          tom,
                          Map.of(
                              "client_id",
                              "th-k3-nw",
                              "title",
                              "Northwind renewal",
                              "text",
                              "Waiting on legal review.",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();

      // Open a proactive routine wake + turn on the desk thread.
      var wakes = new WakeStore(bench.stores.db(), bench.stores.clock());
      var wakePayload = new LinkedHashMap<String, Object>();
      wakePayload.put("routine_id", routineId);
      wakePayload.put("run_id", "00000000-0000-7000-8000-000000000901");
      wakePayload.put("trigger_kind", "schedule");
      wakePayload.put("trigger_label", "weekdays 08:30");
      var wake =
          wakes
              .enqueue(
                  "claude-code",
                  deskThreadId,
                  WakeStore.TriggerKind.SCHEDULE,
                  "routine:" + routineId + ":" + deskThreadId,
                  YamlUtil.dumpJson(wakePayload),
                  now,
                  3)
              .wake();
      var sessionId = "chat-k3-golden";
      new ChatStore(bench.stores.db())
          .open(
              new ChatStore.Chat(
                  sessionId,
                  bench.samId,
                  "acme",
                  "desk",
                  "claude-code",
                  "default",
                  true,
                  "host",
                  false,
                  false,
                  0L,
                  now,
                  null,
                  deskThreadId));
      new TurnStore(bench.stores.db(), bench.stores.streamLog())
          .claimProactive(deskThreadId, "claude-code", sessionId, wake.id() + "#1", null);

      var companyStores =
          CompanyStores.open(bench.stores.db(), bench.stores.streamLog(), bench.stores.clock());
      var scope =
          new CompanyActionScope(
              deskThreadId,
              opsCh,
              bench.samId,
              sessionId,
              ApprovalPolicy.ASK_OUTBOUND,
              0,
              5,
              Set.of(deskThreadId),
              "claude-code",
              routineId,
              "Chief of Staff",
              true,
              true);
      var actions = new SailCompanyActions(companyStores, scope);

      // K3a + K3f: outbound post_message approval + routine_woke note.
      var gated =
          actions.execute(
              "post_message",
              Map.of(
                  "thread_id",
                  targetThreadId,
                  "text",
                  "Heads up: Northwind legal redlines are ready for sign-off before Friday.",
                  "mentions",
                  List.of(bench.tomId)));
      assertEquals("approval_required", gated.get("status"));
      recorder.pinId(
          gated.get("approval_key").toString(),
          "post_message:0000000000000000000000000000000000000000000000000000000000000001");
      var askMsgId = deskThreadId + "." + gated.get("ask_seq");

      recorder.record(http::send, "inbox-approval-post-message", "GET", "/v1/inbox", sam, null);
      recorder.record(
          http::send,
          "thread-messages-routine-woke-and-ask",
          "GET",
          "/v1/threads/" + deskThreadId + "/messages?limit=50",
          sam,
          null);

      // K3c: answer with edited_text.
      recorder.record(
          http::send,
          "ask-answered-edited-text",
          "POST",
          "/v1/threads/" + deskThreadId + "/messages/" + askMsgId + ":answer",
          sam,
          Map.of(
              "client_id",
              "ans-k3-edit",
              "decision",
              "allow",
              "edited_text",
              "Northwind legal redlines are ready for sign-off."));

      // K3d: second post_message answered with allow_always -> routine grants list + delete.
      var gated2 =
          actions.execute(
              "post_message",
              Map.of(
                  "thread_id",
                  targetThreadId,
                  "text",
                  "Reminder: send final contract packet today."));
      var askMsgId2 = deskThreadId + "." + gated2.get("ask_seq");
      recorder.record(
          http::send,
          "ask-answered-allow-always",
          "POST",
          "/v1/threads/" + deskThreadId + "/messages/" + askMsgId2 + ":answer",
          sam,
          Map.of("client_id", "ans-k3-always", "decision", "allow_always"));

      var grantsResp =
          recorder.record(
              http::send,
              "routine-grants",
              "GET",
              "/v1/routines/" + routineId + "/grants",
              sam,
              null);
      @SuppressWarnings("unchecked")
      var grantId =
          ((List<Map<String, Object>>) grantsResp.get("grants")).getFirst().get("id").toString();
      recorder.record(
          http::send,
          "routine-grant-deleted",
          "DELETE",
          "/v1/routines/" + routineId + "/grants/" + grantId,
          sam,
          null);

      // K3b: spawn_plan batch approval.
      var blueprintScope =
          new CompanyActionScope(
              deskThreadId,
              opsCh,
              bench.samId,
              sessionId,
              ApprovalPolicy.ASK_BLUEPRINT,
              0,
              5,
              Set.of(deskThreadId),
              "claude-code",
              routineId,
              "Chief of Staff",
              true,
              true);
      var planGated =
          new SailCompanyActions(companyStores, blueprintScope)
              .execute(
                  "spawn_plan",
                  Map.of(
                      "threads",
                      List.of(
                          Map.of(
                              "title",
                              "Verify staging deploy",
                              "prompt",
                              "Check rollout status.",
                              "agent",
                              "claude-code"),
                          Map.of(
                              "channel_id",
                              salesCh,
                              "title",
                              "Draft renewal summary",
                              "prompt",
                              "Prepare Q4 summary.",
                              "agent",
                              "codex"))));
      assertEquals("approval_required", planGated.get("status"));
      recorder.record(http::send, "inbox-approval-spawn-plan", "GET", "/v1/inbox", sam, null);

      // K3e: agent_paused inbox item.
      var routines = new RoutineStore(bench.stores.db(), bench.stores.clock());
      routines.recordHardFailure(routineId, "Container failed to start", 1);
      new InboxStore(bench.stores.db(), bench.stores.streamLog(), bench.stores.clock())
          .postAgentPaused(
              bench.samId,
              deskThreadId,
              routineId,
              "Chief of Staff",
              3,
              "Container failed to start",
              "Chief of Staff paused after 3 failures: Container failed to start.");
      recorder.record(http::send, "inbox-agent-paused", "GET", "/v1/inbox", sam, null);

      // K3g: routine runs with noop and skipped_precheck statuses.
      var run1 =
          routines.claimTriggered(routineId, "schedule", false, now.plusSeconds(10)).orElseThrow();
      routines.attachThread(run1.run().id(), routineId, deskThreadId, false);
      routines.finishTurnForThread(deskThreadId, 0L, "subscription", false, now.plusSeconds(15));

      var run2 =
          routines.claimTriggered(routineId, "schedule", false, now.plusSeconds(20)).orElseThrow();
      routines.attachThread(run2.run().id(), routineId, deskThreadId, false);
      routines.completeActiveRun(
          run2.run().id(),
          RoutineTypes.RunStatus.SKIPPED_PRECHECK,
          0L,
          "Skipped precheck: no new tickets",
          null,
          now.plusSeconds(21));

      recorder.record(
          http::send,
          "routine-runs-quiet",
          "GET",
          "/v1/routines/" + routineId + "/runs?limit=5",
          sam,
          null);
    }
  }
}
