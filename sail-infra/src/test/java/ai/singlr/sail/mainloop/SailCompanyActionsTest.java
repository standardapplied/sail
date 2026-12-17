/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.store.InboxItem;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.ThreadStore;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.Callable;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Policy, isolation, spawn-depth, cap, and Inbox-approval tests for {@link SailCompanyActions}. */
class SailCompanyActionsTest {

  @TempDir Path tempDir;

  @Test
  @SuppressWarnings("unchecked")
  void restrictedChannelAndRestrictedThreadNeverLeakOnReadsOrWrites() {
    try (var world = new CompanyTestWorld(tempDir)) {
      var actions =
          new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.ASK_OUTBOUND, 0));

      var channelsResp = actions.execute("channels", Map.of());
      assertEquals(true, channelsResp.get("ok"));
      var channels =
          (List<Map<String, Object>>)
              ((Map<String, Object>) channelsResp.get("data")).get("channels");
      assertTrue(channels.stream().noneMatch(c -> world.restrictedChannelId.equals(c.get("id"))));
      assertTrue(channels.stream().anyMatch(c -> world.opsChannelId.equals(c.get("id"))));

      var restrictedThreads =
          actions.execute("threads", Map.of("channel_id", world.restrictedChannelId));
      assertEquals(false, restrictedThreads.get("ok"));
      assertEquals("error", restrictedThreads.get("status"));

      var opsThreads = actions.execute("threads", Map.of("channel_id", world.opsChannelId));
      assertEquals(true, opsThreads.get("ok"));
      var visibleThreads =
          (List<Map<String, Object>>) ((Map<String, Object>) opsThreads.get("data")).get("threads");
      assertTrue(
          visibleThreads.stream()
              .noneMatch(t -> world.restrictedThreadInOpsId.equals(t.get("id"))));

      assertEquals(
          false,
          actions
              .execute("thread", Map.of("thread_id", world.restrictedChannelThreadId))
              .get("ok"));
      assertEquals(
          false,
          actions.execute("thread", Map.of("thread_id", world.restrictedThreadInOpsId)).get("ok"));

      var tasksResp = actions.execute("tasks", Map.of());
      var tasks =
          (List<Map<String, Object>>) ((Map<String, Object>) tasksResp.get("data")).get("tasks");
      assertTrue(
          tasks.stream()
              .noneMatch(t -> world.restrictedChannelThreadId.equals(t.get("thread_id"))));

      var spawnDenied =
          actions.execute(
              "spawn_thread",
              Map.of(
                  "channel_id",
                  world.restrictedChannelId,
                  "title",
                  "Sneak",
                  "prompt",
                  "Attempt restricted channel spawn"));
      assertEquals(false, spawnDenied.get("ok"));
      assertEquals("error", spawnDenied.get("status"));

      var postDenied =
          actions.execute(
              "post_message",
              Map.of("thread_id", world.restrictedThreadInOpsId, "text", "Sneak post"));
      assertEquals(false, postDenied.get("ok"));
      assertEquals("error", postDenied.get("status"));

      var taskDenied =
          actions.execute(
              "task_set", Map.of("thread_id", world.restrictedThreadInOpsId, "stage", "ready"));
      assertEquals(false, taskDenied.get("ok"));
      assertEquals("error", taskDenied.get("status"));

      assertEquals(
          0,
          world
              .stores
              .inbox()
              .page(world.adaId, InboxStore.Filter.ACTIVE, null, 20)
              .value()
              .items()
              .size(),
          "Refused restricted targets must never create Inbox approval cards");
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void spawnPolicyFollowsLockedOwnerRulingTwoAndSingleUseApprovalKeys() {
    try (var world = new CompanyTestWorld(tempDir)) {
      var outbound =
          new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.ASK_OUTBOUND, 0));

      var ownChannelSpawn =
          outbound.execute(
              "spawn_thread",
              Map.of(
                  "channel_id",
                  world.opsChannelId,
                  "title",
                  "Sub-investigation",
                  "prompt",
                  "Audit latency spikes",
                  "runtime",
                  "harness"));
      assertEquals(true, ownChannelSpawn.get("ok"), String.valueOf(ownChannelSpawn));
      var data = (Map<String, Object>) ownChannelSpawn.get("data");
      assertEquals(1, data.get("spawn_depth"));
      assertEquals(world.mainThreadId, data.get("parent_thread_id"));
      assertEquals("harness", data.get("runtime"));
      var childThreadId = (String) data.get("thread_id");
      var persistedChild = world.stores.threads().thread(world.adaId, childThreadId).value();
      assertEquals(
          world.mainThreadId,
          persistedChild.parentThreadId(),
          "ThreadSpawner must persist real parent_thread_id via ThreadStore.createChild");
      assertEquals(1, persistedChild.spawnDepth());
      assertEquals(
          "Audit latency spikes",
          persistedChild.last().text(),
          "Spawned child thread should persist its initial prompt message");
      assertEquals(
          List.of(childThreadId),
          world.stores.threads().listChildren(world.adaId, world.mainThreadId).stream()
              .map(ThreadStore.Thread::id)
              .toList());

      var postChild =
          outbound.execute(
              "post_message", Map.of("thread_id", childThreadId, "text", "Follow-up in child"));
      assertEquals(true, postChild.get("ok"), "Posting to a spawned child thread must be auto");

      var crossChannelSpawn =
          outbound.execute(
              "spawn_thread",
              Map.of(
                  "channel_id",
                  world.engChannelId,
                  "title",
                  "Cross-channel escalation",
                  "prompt",
                  "Check eng backlog"));
      assertEquals(false, crossChannelSpawn.get("ok"));
      assertEquals("approval_required", crossChannelSpawn.get("status"));
      assertNotNull(crossChannelSpawn.get("approval_request_id"));
      assertNotNull(crossChannelSpawn.get("approval_key"));
      assertNotNull(crossChannelSpawn.get("ask_seq"));

      var inbox =
          world.stores.inbox().page(world.adaId, InboxStore.Filter.ACTIVE, null, 20).value();
      assertTrue(
          inbox.items().stream().anyMatch(item -> item.kind() == InboxItem.Kind.APPROVAL),
          "Cross-channel spawn under ask_outbound must create real Inbox approval item");

      var blueprint =
          new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.ASK_BLUEPRINT, 0));
      var blueprintResp =
          blueprint.execute(
              "spawn_thread",
              Map.of(
                  "channel_id", world.opsChannelId, "title", "Blueprint child", "prompt", "Plan"));
      assertEquals("approval_required", blueprintResp.get("status"));

      var approvedKey =
          SailCompanyActions.approvalKey(
              "spawn_thread",
              SailCompanyActions.spawnCanonicalArgs(
                  world.engChannelId, "Approved child", "Exact prompt", null, null));
      var preApproved =
          new SailCompanyActions(
              world.stores,
              world.scope(ApprovalPolicy.ASK_ALL, 0),
              ThreadSpawner.overThreadStore(world.stores.threads()),
              Set.of(approvedKey),
              null);
      var tampered =
          preApproved.execute(
              "spawn_thread",
              Map.of(
                  "channel_id",
                  world.engChannelId,
                  "title",
                  "Approved child",
                  "prompt",
                  "Tampered prompt"));
      assertEquals(
          "approval_required",
          tampered.get("status"),
          "Approval key must bind every argument including prompt");

      var allowed =
          preApproved.execute(
              "spawn_thread",
              Map.of(
                  "channel_id",
                  world.engChannelId,
                  "title",
                  "Approved child",
                  "prompt",
                  "Exact prompt"));
      assertEquals(true, allowed.get("ok"), String.valueOf(allowed));

      var replayed =
          preApproved.execute(
              "spawn_thread",
              Map.of(
                  "channel_id",
                  world.engChannelId,
                  "title",
                  "Approved child",
                  "prompt",
                  "Exact prompt"));
      assertEquals(
          "approval_required", replayed.get("status"), "Approval key must be strictly single-use");
    }
  }

  @Test
  void taskSetEnforcesApprovalPolicyOnUnownedThreadsAndAskAll() {
    try (var world = new CompanyTestWorld(tempDir)) {
      var outbound =
          new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.ASK_OUTBOUND, 0));

      var ownTask =
          outbound.execute(
              "task_set",
              Map.of(
                  "thread_id",
                  world.mainThreadId,
                  "stage",
                  "ready",
                  "accountable",
                  world.adaId,
                  "needs",
                  world.bobId));
      assertEquals(true, ownTask.get("ok"), String.valueOf(ownTask));

      var unownedTask =
          outbound.execute(
              "task_set", Map.of("thread_id", world.otherThreadId, "needs", world.adaId));
      assertEquals(false, unownedTask.get("ok"));
      assertEquals("approval_required", unownedTask.get("status"));
      assertNotNull(unownedTask.get("approval_request_id"));

      var askAll = new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.ASK_ALL, 0));
      var ownUnderAskAll =
          askAll.execute("task_set", Map.of("thread_id", world.mainThreadId, "needs", world.bobId));
      assertEquals("approval_required", ownUnderAskAll.get("status"));

      var approvalKey = (String) ownUnderAskAll.get("approval_key");
      var approvedAskAll =
          new SailCompanyActions(
              world.stores,
              world.scope(ApprovalPolicy.ASK_ALL, 0),
              ThreadSpawner.overThreadStore(world.stores.threads()),
              Set.of(approvalKey),
              null);
      var executed =
          approvedAskAll.execute(
              "task_set", Map.of("thread_id", world.mainThreadId, "needs", world.bobId));
      assertEquals(true, executed.get("ok"), String.valueOf(executed));
    }
  }

  @Test
  void spawnEnforcesMaxDepthTwoAndAtomicPerRunCap() throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      var depthTwo = new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.AUTO, 2));
      var tooDeep =
          depthTwo.execute(
              "spawn_thread",
              Map.of("channel_id", world.opsChannelId, "title", "Depth 3", "prompt", "Must fail"));
      assertEquals(false, tooDeep.get("ok"));
      assertEquals("error", tooDeep.get("status"));
      assertTrue(String.valueOf(tooDeep.get("error")).contains("Maximum spawn depth"));

      var counter = new AtomicInteger();
      ThreadSpawner countingSpawner =
          (ch, parent, title, prompt, agent, runtime, creator) ->
              new ThreadSpawner.SpawnedThread(
                  "child-" + counter.incrementAndGet(),
                  ch,
                  parent,
                  title,
                  prompt,
                  agent,
                  runtime,
                  1);
      var concurrentActions =
          new SailCompanyActions(
              world.stores,
              world.scope(ApprovalPolicy.ASK_OUTBOUND, 0),
              countingSpawner,
              Set.of(),
              null);

      try (var pool = Executors.newVirtualThreadPerTaskExecutor()) {
        var calls = new ArrayList<Callable<Map<String, Object>>>();
        for (var i = 0; i < 12; i++) {
          var idx = i;
          calls.add(
              () ->
                  concurrentActions.execute(
                      "spawn_thread",
                      Map.of(
                          "channel_id",
                          world.opsChannelId,
                          "title",
                          "Child " + idx,
                          "prompt",
                          "Work " + idx)));
        }
        var results = pool.invokeAll(calls);
        var succeeded = 0;
        var refused = 0;
        for (var future : results) {
          var r = future.get();
          if (Boolean.TRUE.equals(r.get("ok"))) {
            succeeded++;
          } else {
            refused++;
          }
        }
        assertEquals(CompanyActionScope.DEFAULT_MAX_CHILDREN_PER_RUN, succeeded);
        assertEquals(7, refused);
        assertEquals(CompanyActionScope.DEFAULT_MAX_CHILDREN_PER_RUN, counter.get());
      }
    }
  }

  @Test
  void postMessageGatingUsesUniqueRequestsAndPreservesRestrictedVisibilityOnSpawn() {
    try (var world = new CompanyTestWorld(tempDir)) {
      var actions =
          new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.ASK_OUTBOUND, 0));

      var ownPost =
          actions.execute(
              "post_message",
              Map.of(
                  "thread_id",
                  world.mainThreadId,
                  "text",
                  "Daily update ready.",
                  "mentions",
                  List.of(world.bobId)));
      assertEquals(true, ownPost.get("ok"), String.valueOf(ownPost));

      var outbound1 =
          actions.execute(
              "post_message",
              Map.of("thread_id", world.otherThreadId, "text", "First cross-thread ping"));
      var outbound2 =
          actions.execute(
              "post_message",
              Map.of("thread_id", world.otherThreadId, "text", "Second cross-thread ping"));
      assertEquals("approval_required", outbound1.get("status"));
      assertEquals("approval_required", outbound2.get("status"));
      assertNotEquals(
          outbound1.get("approval_request_id"),
          outbound2.get("approval_request_id"),
          "Each gated request must mint a unique AskStore requestId so earlier asks are never withdrawn");
      assertEquals(2, actions.pendingApprovals().size());

      var askResp =
          actions.execute(
              "ask",
              Map.of(
                  "question",
                  "Should we ship tonight?",
                  "options",
                  List.of("Ship now", "Wait for tomorrow")));
      assertEquals("approval_required", askResp.get("status"));
      assertNotNull(askResp.get("ask_seq"));

      var inbox =
          world.stores.inbox().page(world.adaId, InboxStore.Filter.ACTIVE, null, 20).value();
      assertEquals(
          2,
          inbox.items().stream().filter(item -> item.kind() == InboxItem.Kind.APPROVAL).count(),
          "Both outbound approval items must remain open in Inbox");
      assertTrue(
          inbox.items().stream().anyMatch(item -> item.kind() == InboxItem.Kind.ASK),
          "ask must create a real Inbox AskCard (Kind.ASK)");

      var restrictedParent =
          world
              .stores
              .threads()
              .createThread(
                  world.adaId,
                  world.opsChannelId,
                  "t-restricted-parent",
                  "Restricted Matter",
                  "Confidential matter",
                  ThreadStore.Visibility.RESTRICTED,
                  List.of())
              .value()
              .id();
      var restrictedSpawner = ThreadSpawner.overThreadStore(world.stores.threads());
      var restrictedChild =
          restrictedSpawner.spawn(
              world.opsChannelId,
              restrictedParent,
              "Child of Restricted",
              "Stay restricted",
              null,
              null,
              world.adaId);
      var loadedChild =
          world.stores.threads().thread(world.adaId, restrictedChild.threadId()).value();
      assertEquals(
          ThreadStore.Visibility.RESTRICTED,
          loadedChild.visibility(),
          "Spawning under a restricted parent must preserve RESTRICTED visibility");
      assertEquals(restrictedParent, loadedChild.parentThreadId());
      assertEquals(1, loadedChild.spawnDepth());

      var grandChild =
          restrictedSpawner.spawn(
              world.opsChannelId,
              loadedChild.id(),
              "Grandchild",
              "Depth 2 allowed",
              null,
              null,
              world.adaId);
      assertEquals(2, grandChild.spawnDepth());
      assertEquals(
          loadedChild.id(),
          world
              .stores
              .threads()
              .thread(world.adaId, grandChild.threadId())
              .value()
              .parentThreadId());
      assertThrows(
          IllegalArgumentException.class,
          () ->
              restrictedSpawner.spawn(
                  world.opsChannelId,
                  grandChild.threadId(),
                  "Depth 3 refused",
                  "Must fail",
                  null,
                  null,
                  world.adaId),
          "ThreadStore.createChild must refuse depth > 2");
    }
  }

  @Test
  void invalidFiltersFailLoudlyAndSkillStaysCompact() {
    try (var world = new CompanyTestWorld(tempDir)) {
      var actions = new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.AUTO, 0));

      var badStage = actions.execute("tasks", Map.of("stage", "nonexistent_stage"));
      assertEquals(false, badStage.get("ok"));
      assertTrue(String.valueOf(badStage.get("error")).contains("Unknown stage"));

      var badState = actions.execute("inbox", Map.of("state", "archived"));
      assertEquals(false, badState.get("ok"));
      assertTrue(String.valueOf(badState.get("error")).contains("Unknown inbox state"));
    }

    for (var policy : ApprovalPolicy.values()) {
      assertEquals(policy, ApprovalPolicy.of(policy.wire()).orElseThrow());
    }
    assertTrue(ApprovalPolicy.of("unknown").isEmpty());
    assertTrue(ApprovalPolicy.of(null).isEmpty());

    assertFalse(CompanySkill.SKILL_MD.isBlank());
    assertTrue(CompanySkill.SKILL_MD.contains("sail company channels"));
    assertTrue(CompanySkill.SKILL_MD.contains("sail company spawn"));
    assertTrue(CompanySkill.SKILL_MD.contains("sail company task set"));
    assertTrue(CompanySkill.SKILL_MD.contains("sail company ask"));
    var wordCount = CompanySkill.SKILL_MD.trim().split("\\s+").length;
    assertTrue(wordCount <= 180, "SKILL_MD should stay ~150 tokens, got words=" + wordCount);
  }
}
