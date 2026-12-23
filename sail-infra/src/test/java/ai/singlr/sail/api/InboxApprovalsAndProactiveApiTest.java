/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.mainloop.ApprovalPolicy;
import ai.singlr.sail.mainloop.CompanyActionScope;
import ai.singlr.sail.mainloop.CompanyStores;
import ai.singlr.sail.mainloop.SailCompanyActions;
import ai.singlr.sail.mainloop.ThreadSpawner;
import ai.singlr.sail.routine.RoutineGrantStore;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.TokenStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end API and policy tests for K3 (Slice 3: Inbox approvals and proactive agents):
 * structured {@code approval} payloads on {@code inbox_item} and {@code ask} (K3a), batch {@code
 * spawn_plan} approvals (K3b), {@code edited_text} enforcement on {@code :answer} (K3c), {@code
 * allow_always} standing grants + {@code /v1/routines/{id}/grants} routes (K3d), {@code
 * agent_paused} inbox kind + auto-resolve on {@code :resume} (K3e), {@code routine_woke} note
 * dividers (K3f), {@code noop}/{@code skipped_precheck} run statuses (K3g), and eager desk threads
 * with {@code thread.routine} (K3h).
 */
class InboxApprovalsAndProactiveApiTest {

  private static final Duration WAIT = Duration.ofSeconds(10);

  @TempDir Path tempDir;

  @Test
  @SuppressWarnings("unchecked")
  void structuredApprovalEditedTextAllowAlwaysAndGrantsLifecycle() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var ada = http.tokenFor("ada");
      var carol =
          bench.stores.fdes().add("carol", "Carol Outsider", "carol@standardapplied.com", "member");
      var carolToken =
          new TokenStore(bench.stores.db()).create("tok-carol", "member", carol.id(), null).token();

      Acting.system(
          () ->
              new ProjectStore(bench.stores.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: acme\nagent:\n  type: claude-code\n"
                              + "  install: [claude-code, codex]\n")));
      var opsCh = bench.acmeChannel.id();
      http.send("POST", "/v1/channels/" + opsCh + "/members", sam, Map.of("id", bench.adaId));
      var salesCh =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          ada,
                          Map.of("client_id", "ch-sales", "name", "sales"))
                      .body())
              .get("id")
              .toString();
      http.send("POST", "/v1/channels/" + salesCh + "/members", ada, Map.of("id", bench.samId));
      http.send("POST", "/v1/channels/" + salesCh + "/members", ada, Map.of("id", bench.tomId));

      // K3h: creating a reuse_thread routine eagerly creates its desk thread with thread.routine.
      var createdRoutineResp =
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
                  "Review open items.",
                  "thread_mode",
                  "reuse_thread",
                  "approval_policy",
                  "ask_outbound"));
      assertEquals(201, createdRoutineResp.statusCode(), createdRoutineResp.body());
      var routineBody = YamlUtil.parseMap(createdRoutineResp.body());
      var routineId = routineBody.get("id").toString();
      var deskThreadId = routineBody.get("thread_id").toString();
      assertNotNull(deskThreadId);

      var deskResp = http.send("GET", "/v1/threads/" + deskThreadId, sam, null);
      assertEquals(200, deskResp.statusCode(), deskResp.body());
      var deskRoutine = (Map<String, Object>) YamlUtil.parseMap(deskResp.body()).get("routine");
      assertNotNull(deskRoutine);
      assertEquals(routineId, deskRoutine.get("id"));
      assertEquals("deal-chief", deskRoutine.get("slug"));
      assertEquals("Chief of Staff", deskRoutine.get("name"));

      // Target thread in #sales that Sam belongs to.
      var targetThreadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + salesCh + "/threads",
                          ada,
                          Map.of(
                              "client_id",
                              "th-nw",
                              "title",
                              "Northwind renewal",
                              "text",
                              "Waiting on legal.",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();

      // Open a proactive routine wake + turn on the desk thread.
      var now = bench.stores.clock().instant();
      var wakes = new WakeStore(bench.stores.db(), bench.stores.clock());
      var wakePayload = new LinkedHashMap<String, Object>();
      wakePayload.put("routine_id", routineId);
      wakePayload.put("run_id", "run-k3-1");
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
      var sessionId = "chat-desk-k3";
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

      // K3a + K3f: outbound post_message > 280 chars pauses for Inbox approval and writes
      // routine_woke note.
      var longDraft = "D".repeat(350) + " — proposed follow-up for Northwind renewal.";
      var firstCall =
          actions.execute(
              "post_message",
              Map.of(
                  "thread_id",
                  targetThreadId,
                  "text",
                  longDraft,
                  "mentions",
                  List.of(bench.adaId)));
      assertEquals(Boolean.FALSE, firstCall.get("ok"));
      assertEquals("approval_required", firstCall.get("status"));
      var originalKey = firstCall.get("approval_key").toString();

      // Verify K3f routine_woke note (seq 1) precedes ask message (seq 2); messages API returns
      // newest first.
      var msgsResp = http.send("GET", "/v1/threads/" + deskThreadId + "/messages", sam, null);
      assertEquals(200, msgsResp.statusCode(), msgsResp.body());
      var msgs = (List<Map<String, Object>>) YamlUtil.parseMap(msgsResp.body()).get("messages");
      assertEquals(2, msgs.size());
      var askMsg = msgs.get(0);
      var wokeMsg = msgs.get(1);
      assertEquals("note", wokeMsg.get("kind"));
      assertEquals("routine_woke", wokeMsg.get("reason"));
      assertEquals(routineId, wokeMsg.get("routine_id"));
      assertEquals("run-k3-1", wokeMsg.get("run_id"));
      assertEquals("schedule", wokeMsg.get("trigger_kind"));
      assertEquals("weekdays 08:30", wokeMsg.get("trigger_label"));
      assertEquals("Woke on schedule, weekdays 08:30", wokeMsg.get("text"));

      assertEquals("ask", askMsg.get("kind"));
      var askObj = (Map<String, Object>) askMsg.get("ask");
      var askApproval = (Map<String, Object>) askObj.get("approval");
      assertNotNull(askApproval);
      assertEquals("post_message", askApproval.get("action"));
      assertEquals(longDraft, askApproval.get("text"), "full unclipped text on ask.approval");
      assertEquals(salesCh, askApproval.get("target_channel_id"));
      assertEquals("sales", askApproval.get("target_channel_name"));
      assertEquals(targetThreadId, askApproval.get("target_thread_id"));
      assertEquals("Northwind renewal", askApproval.get("target_thread_title"));
      assertEquals(List.of(bench.adaId), askApproval.get("mentions"));

      // Verify K3a structured approval on GET /v1/inbox item.
      var inboxResp = http.send("GET", "/v1/inbox", sam, null);
      assertEquals(200, inboxResp.statusCode(), inboxResp.body());
      var items = (List<Map<String, Object>>) YamlUtil.parseMap(inboxResp.body()).get("items");
      assertEquals(1, items.size());
      var inboxItem = items.getFirst();
      assertEquals("approval", inboxItem.get("kind"));
      assertEquals(List.of("allow", "allow_always", "deny"), inboxItem.get("options"));
      var inboxApproval = (Map<String, Object>) inboxItem.get("approval");
      assertNotNull(inboxApproval);
      assertEquals("post_message", inboxApproval.get("action"));
      assertEquals("claude-code", inboxApproval.get("agent"));
      assertEquals(routineId, inboxApproval.get("routine_id"));
      assertEquals("Chief of Staff", inboxApproval.get("routine_name"));
      assertEquals(longDraft, inboxApproval.get("text"));
      var alwaysScope = (Map<String, Object>) inboxApproval.get("always_allow_scope");
      assertNotNull(alwaysScope);
      assertEquals("channel_outbound_post", alwaysScope.get("kind"));
      assertEquals(salesCh, alwaysScope.get("channel_id"));
      assertEquals("sales", alwaysScope.get("channel_name"));

      // K3c: answering with edited_text + deny or blank edited_text is rejected (422).
      var askMessageId = inboxItem.get("message").toString();
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/threads/" + deskThreadId + "/messages/" + askMessageId + ":answer",
                  sam,
                  Map.of("client_id", "ans-bad-1", "decision", "deny", "edited_text", "nope"))
              .statusCode());
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/threads/" + deskThreadId + "/messages/" + askMessageId + ":answer",
                  sam,
                  Map.of("client_id", "ans-bad-2", "decision", "allow", "edited_text", "   "))
              .statusCode());
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/threads/" + deskThreadId + "/messages/" + askMessageId + ":answer",
                  sam,
                  Map.of("client_id", "ans-bad-nul", "decision", "allow", "edited_text", "hi\0bad"))
              .statusCode());

      // K3c: answer with decision: allow + edited_text.
      var approvedEdited = "Short approved update for Northwind renewal.";
      var answerResp =
          http.send(
              "POST",
              "/v1/threads/" + deskThreadId + "/messages/" + askMessageId + ":answer",
              sam,
              Map.of(
                  "client_id", "ans-edit-1", "decision", "allow", "edited_text", approvedEdited));
      assertEquals(201, answerResp.statusCode(), answerResp.body());
      var answerMsg = YamlUtil.parseMap(answerResp.body());
      assertEquals(
          approvedEdited, ((Map<String, Object>) answerMsg.get("answer")).get("edited_text"));

      // Enforce edited_text server-side on resume:
      var editedKey =
          SailCompanyActions.postApprovalKey(targetThreadId, approvedEdited, List.of(bench.adaId));
      var resumedActions =
          new SailCompanyActions(
              companyStores,
              scope,
              ThreadSpawner.overThreadStore(companyStores.threads(), companyStores.messages()),
              Set.of(),
              List.of(
                  new SailCompanyActions.EditedOverride(originalKey, editedKey, approvedEdited)),
              null);
      // 1. Agent trying a tampered text is blocked.
      var tampered =
          resumedActions.execute(
              "post_message",
              Map.of(
                  "thread_id",
                  targetThreadId,
                  "text",
                  "Tampered unauthorized text!",
                  "mentions",
                  List.of(bench.adaId)));
      assertEquals(Boolean.FALSE, tampered.get("ok"));
      assertEquals("approval_required", tampered.get("status"));

      // 2. Agent retrying its original draft gets the human's edited_text substituted!
      var retriedOriginal =
          resumedActions.execute(
              "post_message",
              Map.of(
                  "thread_id",
                  targetThreadId,
                  "text",
                  longDraft,
                  "mentions",
                  List.of(bench.adaId)));
      assertEquals(Boolean.TRUE, retriedOriginal.get("ok"), retriedOriginal.toString());
      var targetMsgs =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      http.send("GET", "/v1/threads/" + targetThreadId + "/messages", ada, null)
                          .body())
                  .get("messages");
      assertEquals(approvedEdited, targetMsgs.getFirst().get("text"));

      // 3. Single-use: repeating the edited call requires fresh approval.
      var secondPost =
          resumedActions.execute(
              "post_message",
              Map.of(
                  "thread_id",
                  targetThreadId,
                  "text",
                  approvedEdited,
                  "mentions",
                  List.of(bench.adaId)));
      assertEquals(Boolean.FALSE, secondPost.get("ok"));
      assertEquals("approval_required", secondPost.get("status"));

      // K3d + K3c combined: allow_always WITH edited_text records standing grant AND still enforces
      // edited_text on the resumed post (never silently posting the agent's unedited draft!).
      var secondAskId = deskThreadId + "." + secondPost.get("ask_seq");
      var combinedEdited = "Approved combined edit + always allow in #sales.";
      var allowAlwaysResp =
          http.send(
              "POST",
              "/v1/threads/" + deskThreadId + "/messages/" + secondAskId + ":answer",
              sam,
              Map.of(
                  "client_id",
                  "ans-always-1",
                  "decision",
                  "allow_always",
                  "edited_text",
                  combinedEdited));
      assertEquals(201, allowAlwaysResp.statusCode(), allowAlwaysResp.body());

      // Retrying the original draft with the override MUST post combinedEdited, NOT approvedEdited!
      var secondOrigKey = secondPost.get("approval_key").toString();
      var secondEditedKey =
          SailCompanyActions.postApprovalKey(targetThreadId, combinedEdited, List.of(bench.adaId));
      var combinedResumed =
          new SailCompanyActions(
              companyStores,
              scope,
              ThreadSpawner.overThreadStore(companyStores.threads(), companyStores.messages()),
              Set.of(),
              List.of(
                  new SailCompanyActions.EditedOverride(
                      secondOrigKey, secondEditedKey, combinedEdited)),
              null);
      var combinedPost =
          combinedResumed.execute(
              "post_message",
              Map.of(
                  "thread_id",
                  targetThreadId,
                  "text",
                  approvedEdited,
                  "mentions",
                  List.of(bench.adaId)));
      assertEquals(Boolean.TRUE, combinedPost.get("ok"), combinedPost.toString());
      var afterCombinedMsgs =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      http.send("GET", "/v1/threads/" + targetThreadId + "/messages", ada, null)
                          .body())
                  .get("messages");
      assertEquals(combinedEdited, afterCombinedMsgs.getFirst().get("text"));

      // Future outbound post_message in #sales is now bypassed automatically!
      var autoPosted =
          new SailCompanyActions(companyStores, scope)
              .execute(
                  "post_message",
                  Map.of("thread_id", targetThreadId, "text", "Standing grant post in #sales."));
      assertEquals(Boolean.TRUE, autoPosted.get("ok"), autoPosted.toString());

      // GET /v1/routines/{id}/grants lists the grant; non-member gets 404; non-owner delete 403.
      var grantsResp = http.send("GET", "/v1/routines/" + routineId + "/grants", ada, null);
      assertEquals(200, grantsResp.statusCode(), grantsResp.body());
      var grantsList =
          (List<Map<String, Object>>) YamlUtil.parseMap(grantsResp.body()).get("grants");
      assertEquals(1, grantsList.size());
      var grantId = grantsList.getFirst().get("id").toString();
      assertEquals(salesCh, grantsList.getFirst().get("channel_id"));
      assertEquals("sales", grantsList.getFirst().get("channel_name"));
      assertEquals("post_message", grantsList.getFirst().get("action"));
      assertEquals(bench.samId, grantsList.getFirst().get("granted_by"));

      assertEquals(
          404,
          http.send("GET", "/v1/routines/" + routineId + "/grants", carolToken, null).statusCode());
      assertEquals(
          403,
          http.send("DELETE", "/v1/routines/" + routineId + "/grants/" + grantId, tom, null)
              .statusCode());

      // DELETE /v1/routines/{id}/grants/{grantId} revokes the grant.
      assertEquals(
          204,
          http.send("DELETE", "/v1/routines/" + routineId + "/grants/" + grantId, sam, null)
              .statusCode());
      assertEquals(
          404,
          http.send("DELETE", "/v1/routines/" + routineId + "/grants/" + grantId, sam, null)
              .statusCode());

      // Re-grant and revoke via DELETE /v1/routines/{id}/grants?channel_id=... + unknown query 422.
      new RoutineGrantStore(bench.stores.db(), bench.stores.clock())
          .grant(routineId, salesCh, RoutineGrantStore.ACTION_POST_MESSAGE, bench.samId);
      assertEquals(
          422,
          http.send("DELETE", "/v1/routines/" + routineId + "/grants?bogus=1", sam, null)
              .statusCode());
      assertEquals(
          204,
          http.send(
                  "DELETE",
                  "/v1/routines/" + routineId + "/grants?channel_id=" + salesCh,
                  ada,
                  null)
              .statusCode());
      var emptyGrants =
          (List<?>)
              YamlUtil.parseMap(
                      http.send("GET", "/v1/routines/" + routineId + "/grants", sam, null).body())
                  .get("grants");
      assertTrue(emptyGrants.isEmpty());
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void spawnPlanBatchApprovalAndRefusalGuards() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var opsCh = bench.acmeChannel.id();
      http.send("POST", "/v1/channels/" + opsCh + "/members", sam, Map.of("id", bench.adaId));
      var engCh =
          YamlUtil.parseMap(
                  http.send(
                          "POST", "/v1/channels", sam, Map.of("client_id", "ch-eng", "name", "eng"))
                      .body())
              .get("id")
              .toString();
      var secretCh =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          tom,
                          Map.of("client_id", "ch-sec", "name", "secret"))
                      .body())
              .get("id")
              .toString();
      Acting.system(
          () ->
              new ProjectStore(bench.stores.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: acme\nagent:\n  type: claude-code\n"
                              + "  install: [claude-code, codex]\n")));

      var parentId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + opsCh + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-parent",
                              "title",
                              "Incident triage",
                              "text",
                              "Split work.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      http.send("POST", "/v1/threads/" + parentId + "/agents", sam, Map.of("id", "claude-code"));
      var now = bench.stores.clock().instant();
      var sessionId = "chat-spawn-plan";
      new ChatStore(bench.stores.db())
          .open(
              new ChatStore.Chat(
                  sessionId,
                  bench.samId,
                  "acme",
                  "w1",
                  "claude-code",
                  "default",
                  true,
                  "host",
                  false,
                  false,
                  0L,
                  now,
                  null,
                  parentId));
      new TurnStore(bench.stores.db(), bench.stores.streamLog())
          .claimProactive(parentId, "claude-code", sessionId, "w-sp#1", null);

      var companyStores =
          CompanyStores.open(bench.stores.db(), bench.stores.streamLog(), bench.stores.clock());
      var scope =
          new CompanyActionScope(
              parentId,
              opsCh,
              bench.samId,
              sessionId,
              ApprovalPolicy.ASK_BLUEPRINT,
              0,
              5,
              Set.of(parentId),
              "claude-code",
              null,
              null,
              true,
              true);
      var actions = new SailCompanyActions(companyStores, scope);

      // Validation edge cases: empty list, unknown agent, inaccessible channel.
      assertEquals(
          Boolean.FALSE, actions.execute("spawn_plan", Map.of("threads", List.of())).get("ok"));
      assertEquals(
          Boolean.FALSE,
          actions
              .execute(
                  "spawn_plan",
                  Map.of(
                      "threads",
                      List.of(
                          Map.of("title", "Bad agent", "prompt", "Check", "agent", "bogus-agent"))))
              .get("ok"));
      assertEquals(
          Boolean.FALSE,
          actions
              .execute(
                  "spawn_plan",
                  Map.of(
                      "threads",
                      List.of(
                          Map.of("channel_id", secretCh, "title", "Nope", "prompt", "No access"))))
              .get("ok"));

      // K3b: 2-thread spawn_plan creates ONE Inbox approval with structured spawn_plan.
      var planArgs =
          Map.<String, Object>of(
              "threads",
              List.of(
                  Map.of(
                      "title",
                      "Check DB pool",
                      "prompt",
                      "Inspect pg connections.",
                      "agent",
                      "claude-code"),
                  Map.of(
                      "channel_id",
                      engCh,
                      "title",
                      "Check API latency",
                      "prompt",
                      "Profile p99.",
                      "agent",
                      "codex")));
      var gated = actions.execute("spawn_plan", planArgs);
      assertEquals(Boolean.FALSE, gated.get("ok"));
      assertEquals("approval_required", gated.get("status"));
      var planKey = gated.get("approval_key").toString();

      var inboxItems =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(http.send("GET", "/v1/inbox", sam, null).body()).get("items");
      assertEquals(1, inboxItems.size(), "spawn_plan creates exactly one approval");
      var approval = (Map<String, Object>) inboxItems.getFirst().get("approval");
      assertEquals("spawn_plan", approval.get("action"));
      assertEquals(List.of("allow", "deny"), inboxItems.getFirst().get("options"));
      var plan = (List<Map<String, Object>>) approval.get("spawn_plan");
      assertEquals(2, plan.size());
      assertEquals("Check DB pool", plan.get(0).get("title"));
      assertEquals("acme", plan.get(0).get("channel_name"));
      assertEquals("Check API latency", plan.get(1).get("title"));
      assertEquals("eng", plan.get(1).get("channel_name"));

      // edited_text and allow_always are refused (422) on spawn_plan approvals!
      var askMsgId = inboxItems.getFirst().get("message").toString();
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/threads/" + parentId + "/messages/" + askMsgId + ":answer",
                  sam,
                  Map.of("client_id", "sp-bad-1", "decision", "allow", "edited_text", "nope"))
              .statusCode());
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/threads/" + parentId + "/messages/" + askMsgId + ":answer",
                  sam,
                  Map.of("client_id", "sp-bad-2", "decision", "allow_always"))
              .statusCode());

      // Approve the spawn_plan and execute atomically.
      assertEquals(
          201,
          http.send(
                  "POST",
                  "/v1/threads/" + parentId + "/messages/" + askMsgId + ":answer",
                  sam,
                  Map.of("client_id", "sp-ok", "decision", "allow"))
              .statusCode());
      var resumed =
          new SailCompanyActions(
              companyStores,
              scope,
              ThreadSpawner.overThreadStore(companyStores.threads(), companyStores.messages()),
              Set.of(planKey),
              null);
      var spawned = resumed.execute("spawn_plan", planArgs);
      assertEquals(Boolean.TRUE, spawned.get("ok"), spawned.toString());
      var spawnedThreads =
          (List<Map<String, Object>>) ((Map<String, Object>) spawned.get("data")).get("threads");
      assertEquals(2, spawnedThreads.size());
      assertEquals("Check DB pool", spawnedThreads.get(0).get("title"));
      assertEquals("Check API latency", spawnedThreads.get(1).get("title"));
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void agentPausedInboxKindAndAutoResolveOnResume() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var opsCh = bench.acmeChannel.id();
      http.send("POST", "/v1/channels/" + opsCh + "/members", sam, Map.of("id", bench.adaId));

      var routineResp =
          http.send(
              "POST",
              "/v1/routines",
              sam,
              Map.of(
                  "slug",
                  "prod-monitor",
                  "name",
                  "Prod Monitor",
                  "trigger_kind",
                  "manual",
                  "channel_id",
                  opsCh,
                  "agent",
                  "claude-code",
                  "prompt",
                  "Check prod.",
                  "thread_mode",
                  "reuse_thread"));
      assertEquals(201, routineResp.statusCode());
      var routineBody = YamlUtil.parseMap(routineResp.body());
      var routineId = routineBody.get("id").toString();
      var deskThreadId = routineBody.get("thread_id").toString();

      // Auto-pause the routine after 3 consecutive failures and post agent_paused inbox item (K3e).
      var routines = new RoutineStore(bench.stores.db(), bench.stores.clock());
      routines.recordHardFailure(routineId, "Container timeout", 3);
      routines.recordHardFailure(routineId, "Container timeout", 3);
      var paused = routines.recordHardFailure(routineId, "Container timeout", 3).orElseThrow();
      assertTrue(paused.autoPaused());
      var inboxStore =
          new InboxStore(bench.stores.db(), bench.stores.streamLog(), bench.stores.clock());
      inboxStore.postAgentPaused(
          bench.samId,
          deskThreadId,
          routineId,
          "Prod Monitor",
          3,
          "Container timeout",
          "Prod Monitor paused after 3 failures: Container timeout.");

      var inboxResp = http.send("GET", "/v1/inbox", sam, null);
      assertEquals(200, inboxResp.statusCode());
      var items = (List<Map<String, Object>>) YamlUtil.parseMap(inboxResp.body()).get("items");
      assertEquals(1, items.size());
      var pausedItem = items.getFirst();
      var pausedItemId = pausedItem.get("id").toString();
      assertEquals("agent_paused", pausedItem.get("kind"));
      assertEquals(routineId, pausedItem.get("routine_id"));
      assertEquals("Prod Monitor", pausedItem.get("routine_name"));
      assertEquals(3, ((Number) pausedItem.get("consecutive_failures")).intValue());
      assertEquals("Container timeout", pausedItem.get("paused_reason"));

      // Open SSE stream, call POST /v1/routines/{id}:resume -> marks agent_paused done +
      // inbox.removed!
      try (var stream = http.openStream("/v1/stream", sam)) {
        stream.live(WAIT);
        var resumed = http.send("POST", "/v1/routines/" + routineId + ":resume", sam, null);
        assertEquals(200, resumed.statusCode(), resumed.body());
        var sawRemoved = false;
        for (var i = 0; i < 4; i++) {
          var frame = stream.nextFrame(WAIT);
          if ("inbox.removed".equals(frame.json().get("type"))) {
            var obj = (Map<String, Object>) frame.json().get("object");
            assertEquals(pausedItemId, obj.get("id"));
            sawRemoved = true;
            break;
          }
        }
        assertTrue(sawRemoved, "resuming a paused routine emits personal inbox.removed");
      }

      // Reopening the resolved agent_paused item after resume is refused (409 Conflict).
      var reopen = http.send("POST", "/v1/inbox/" + pausedItemId + ":reopen", sam, null);
      assertEquals(409, reopen.statusCode(), reopen.body());
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void nonCompanyAskRefusesEditedTextAndMcpPermissionCarriesApproval() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      Acting.system(
          () ->
              new ProjectStore(bench.stores.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: acme\nagent:\n  type: claude-code\n"
                              + "  install: [claude-code]\n")));
      var threadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-mcp",
                              "title",
                              "MCP ask",
                              "text",
                              "Run MCP tool.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      http.send("POST", "/v1/threads/" + threadId + "/agents", sam, Map.of("id", "claude-code"));
      var now = Instant.parse("2026-12-20T09:30:00Z");
      var sessionId = "chat-mcp-1";
      new ChatStore(bench.stores.db())
          .open(
              new ChatStore.Chat(
                  sessionId,
                  bench.samId,
                  "acme",
                  "w1",
                  "claude-code",
                  "default",
                  true,
                  "host",
                  false,
                  false,
                  0L,
                  now,
                  null,
                  threadId));
      bench.turnStore.claimProactive(threadId, "claude-code", sessionId, "w-mcp#1", null);
      bench.turns.tap().track(sessionId);

      // Emit an MCP permission request through ThreadTurnTap -> produces structured approval {
      // action: "mcp_tool" }.
      var mcpReq =
          new ChatItem.Permission(
              "req-mcp-1",
              "",
              "",
              ChatItem.ToolKind.MCP,
              "Call linear_create_issue?",
              "",
              new ChatItem.Detail.Other("linear_create_issue", "{}", false),
              List.of(),
              false);
      bench.turns.tap().told(sessionId, mcpReq, 1L);

      var inbox =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(http.send("GET", "/v1/inbox", sam, null).body()).get("items");
      assertEquals(1, inbox.size());
      var approval = (Map<String, Object>) inbox.getFirst().get("approval");
      assertNotNull(approval);
      assertEquals("mcp_tool", approval.get("action"));
      assertEquals("claude-code", approval.get("agent"));

      // Non-company ask rejects edited_text with 422!
      var askMsgId = inbox.getFirst().get("message").toString();
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/threads/" + threadId + "/messages/" + askMsgId + ":answer",
                  sam,
                  Map.of("client_id", "mcp-edit", "decision", "allow", "edited_text", "nope"))
              .statusCode());
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/threads/" + threadId + "/messages/" + askMsgId + ":answer",
                  sam,
                  Map.of("client_id", "mcp-edit-2", "decision", "allow", "edited_text", 123))
              .statusCode());

      // Company ask with deny decision (no approvedKey) and no mentions in approval.
      var companyStores =
          CompanyStores.open(bench.stores.db(), bench.stores.streamLog(), bench.stores.clock());
      var secondThread =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-target",
                              "title",
                              "Target",
                              "text",
                              "Hi",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      var scope =
          new CompanyActionScope(
              threadId,
              bench.acmeChannel.id(),
              bench.samId,
              sessionId,
              ApprovalPolicy.ASK_OUTBOUND,
              0);
      var actions = new SailCompanyActions(companyStores, scope);
      var gated =
          actions.execute(
              "post_message", Map.of("thread_id", secondThread, "text", "Hello without mentions"));
      var companyAskId = threadId + "." + gated.get("ask_seq");
      var denied =
          http.send(
              "POST",
              "/v1/threads/" + threadId + "/messages/" + companyAskId + ":answer",
              sam,
              Map.of("client_id", "co-deny", "decision", "deny", "message", "Not yet"));
      assertEquals(201, denied.statusCode(), denied.body());

      // Company post_message without mentions edited_text path.
      var gated2 =
          actions.execute(
              "post_message", Map.of("thread_id", secondThread, "text", "Second draft"));
      var companyAskId2 = threadId + "." + gated2.get("ask_seq");
      var editedOk =
          http.send(
              "POST",
              "/v1/threads/" + threadId + "/messages/" + companyAskId2 + ":answer",
              sam,
              Map.of(
                  "client_id",
                  "co-edit-no-mentions",
                  "decision",
                  "allow",
                  "edited_text",
                  "Edited no mentions"));
      assertEquals(201, editedOk.statusCode(), editedOk.body());

      // Cover ThreadTurnTap.asked non-MCP permission (approval omitted).
      var bashReq =
          new ChatItem.Permission(
              "req-bash-1",
              "",
              "",
              ChatItem.ToolKind.COMMAND,
              "Run ls?",
              "",
              new ChatItem.Detail.Command("ls", false, false),
              List.of(),
              false);
      bench.turns.tap().told(sessionId, bashReq, 2L);
      var inboxAfter =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(http.send("GET", "/v1/inbox", sam, null).body()).get("items");
      var bashItem =
          inboxAfter.stream()
              .filter(it -> "Run ls?".equals(it.get("text")))
              .findFirst()
              .orElseThrow();
      assertNull(bashItem.get("approval"));
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void roundOneSecurityAndLifecycleRegressions() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var ada = http.tokenFor("ada");
      var opsCh = bench.acmeChannel.id();
      http.send("POST", "/v1/channels/" + opsCh + "/members", sam, Map.of("id", bench.adaId));
      var salesCh =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "ch-sales-r1", "name", "sales-r1"))
                      .body())
              .get("id")
              .toString();
      http.send("POST", "/v1/channels/" + salesCh + "/members", sam, Map.of("id", bench.adaId));
      var targetThread =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + salesCh + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-r1-target",
                              "title",
                              "Customer update",
                              "text",
                              "Draft.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();

      var routineResp =
          http.send(
              "POST",
              "/v1/routines",
              sam,
              Map.of(
                  "slug",
                  "r1-guard",
                  "name",
                  "R1 Guard",
                  "trigger_kind",
                  "manual",
                  "channel_id",
                  opsCh,
                  "agent",
                  "claude-code",
                  "prompt",
                  "Monitor.",
                  "thread_mode",
                  "reuse_thread"));
      assertEquals(201, routineResp.statusCode(), routineResp.body());
      var routineBody = YamlUtil.parseMap(routineResp.body());
      var routineId = routineBody.get("id").toString();
      var deskThreadId = routineBody.get("thread_id").toString();

      var now = bench.stores.clock().instant();
      var sessionId = "chat-r1-guard";
      new ChatStore(bench.stores.db())
          .open(
              new ChatStore.Chat(
                  sessionId,
                  bench.samId,
                  "acme",
                  "w1",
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
          .claimProactive(deskThreadId, "claude-code", sessionId, "w-r1#1", null);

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
              "R1 Guard",
              true,
              true);
      var actions = new SailCompanyActions(companyStores, scope);
      var originalDraft = "Draft outbound update";
      var gated =
          actions.execute("post_message", Map.of("thread_id", targetThread, "text", originalDraft));
      assertEquals("approval_required", gated.get("status"));
      var askMsgId = deskThreadId + "." + gated.get("ask_seq");
      var originalKey = gated.get("approval_key").toString();

      // MAJOR #3: NUL character in edited_text is rejected (422).
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/threads/" + deskThreadId + "/messages/" + askMsgId + ":answer",
                  sam,
                  Map.of("client_id", "nul-1", "decision", "allow", "edited_text", "bad\u0000text"))
              .statusCode());

      // BLOCKER #2: If actor leaves target channel, allow_always fails 403 AND rolls back the ask!
      assertEquals(
          204,
          http.send("DELETE", "/v1/channels/" + salesCh + "/members/" + bench.samId, sam, null)
              .statusCode());
      var refused =
          http.send(
              "POST",
              "/v1/threads/" + deskThreadId + "/messages/" + askMsgId + ":answer",
              sam,
              Map.of("client_id", "left-ch-1", "decision", "allow_always"));
      assertEquals(403, refused.statusCode(), refused.body());
      var stillOpen =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(http.send("GET", "/v1/inbox", sam, null).body()).get("items");
      assertEquals(1, stillOpen.size(), "atomic rollback leaves ask open after grant refusal");

      // Re-add sam to salesCh, then answer allow_always + edited_text together (BLOCKER #1).
      assertEquals(
          201,
          http.send("POST", "/v1/channels/" + salesCh + "/members", ada, Map.of("id", bench.samId))
              .statusCode());
      var editedText = "Human-edited outbound update";
      var answered =
          http.send(
              "POST",
              "/v1/threads/" + deskThreadId + "/messages/" + askMsgId + ":answer",
              sam,
              Map.of(
                  "client_id", "combo-1", "decision", "allow_always", "edited_text", editedText));
      assertEquals(201, answered.statusCode(), answered.body());

      // Resumed post MUST honor edited_text even though the standing grant is already active!
      var editedKey = SailCompanyActions.postApprovalKey(targetThread, editedText, List.of());
      var resumed =
          new SailCompanyActions(
              companyStores,
              scope,
              ThreadSpawner.overThreadStore(companyStores.threads(), companyStores.messages()),
              Set.of(originalKey, editedKey),
              List.of(new SailCompanyActions.EditedOverride(originalKey, editedKey, editedText)),
              null);
      var posted =
          resumed.execute("post_message", Map.of("thread_id", targetThread, "text", originalDraft));
      assertEquals(Boolean.TRUE, posted.get("ok"), posted.toString());
      var postedBody =
          YamlUtil.parseMap(
              http.send("GET", "/v1/threads/" + targetThread + "/messages", sam, null).body());
      var targetMsgs = (List<Map<String, Object>>) postedBody.get("messages");
      assertEquals(editedText, targetMsgs.getFirst().get("text"));

      // Subsequent post without overrides uses the standing grant automatically.
      var fresh = new SailCompanyActions(companyStores, scope);
      assertEquals(
          Boolean.TRUE,
          fresh
              .execute(
                  "post_message", Map.of("thread_id", targetThread, "text", "Follow-up via grant"))
              .get("ok"));

      // Under ASK_ALL, the standing grant is NEVER bypassed.
      var askAllScope =
          new CompanyActionScope(
              deskThreadId,
              opsCh,
              bench.samId,
              sessionId,
              ApprovalPolicy.ASK_ALL,
              0,
              5,
              Set.of(deskThreadId),
              "claude-code",
              routineId,
              "R1 Guard",
              true,
              true);
      var askAllRes =
          new SailCompanyActions(companyStores, askAllScope)
              .execute(
                  "post_message",
                  Map.of("thread_id", targetThread, "text", "Must still ask under ASK_ALL"));
      assertEquals("approval_required", askAllRes.get("status"));

      // MAJOR #6: Updating routine name syncs desk thread title; moving channel detaches old desk
      // thread and creates a new desk thread in the new channel.
      var renamed =
          http.send("PUT", "/v1/routines/" + routineId, sam, Map.of("name", "R1 Guard Renamed"));
      assertEquals(200, renamed.statusCode(), renamed.body());
      var deskAfterRename =
          YamlUtil.parseMap(http.send("GET", "/v1/threads/" + deskThreadId, sam, null).body());
      assertEquals("R1 Guard Renamed", deskAfterRename.get("title"));

      var moved = http.send("PUT", "/v1/routines/" + routineId, sam, Map.of("channel_id", salesCh));
      assertEquals(200, moved.statusCode(), moved.body());
      var newDeskId = YamlUtil.parseMap(moved.body()).get("thread_id").toString();
      assertFalse(newDeskId.equals(deskThreadId));
      var oldDesk =
          YamlUtil.parseMap(http.send("GET", "/v1/threads/" + deskThreadId, sam, null).body());
      assertNull(oldDesk.get("routine"), "old desk thread must be detached after channel move");
      var newDesk =
          YamlUtil.parseMap(http.send("GET", "/v1/threads/" + newDeskId, sam, null).body());
      assertNotNull(newDesk.get("routine"));
    }
  }
}
