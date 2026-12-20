/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.store.WakeStore.ChannelState;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;

/**
 * Shared helper enqueueing a coalesced {@link WakeStore.TriggerKind#CHILD_SETTLED} wake on a child
 * thread's parent when the parent channel is active and has an attached agent.
 */
final class ChildSettlement {

  private static final List<String> INHERITED_KEYS =
      List.of(
          "runtime_kind",
          "session_harness",
          "model",
          "cloak_mode",
          "instructions_md",
          "routine_id",
          "max_budget_micro_usd",
          "silent_on_noop");

  private ChildSettlement() {}

  static void enqueueIfNeeded(
      ThreadStore threads, WakeStore wakes, ThreadStore.Thread child, String status, Instant now) {
    if (wakes == null || child == null || Strings.isBlank(child.parentThreadId())) {
      return;
    }
    var parentOpt = threads.findShared(child.parentThreadId());
    if (parentOpt.isEmpty()) {
      return;
    }
    var parent = parentOpt.get();
    if (wakes.channelState(parent.channelId()) != ChannelState.ACTIVE) {
      return;
    }
    var parentAgent = resolveParentAgent(parent);
    if (parentAgent == null) {
      return;
    }
    var coalesceKey = "child_settled:" + parent.id() + ":" + child.id();
    var payloadMap = new LinkedHashMap<String, Object>();
    copyParentRuntimeMetadata(wakes, parent.id(), payloadMap);
    payloadMap.put("child_thread_id", child.id());
    payloadMap.put("parent_thread_id", parent.id());
    payloadMap.put("status", Strings.isBlank(status) ? "done" : status);
    wakes.enqueue(
        parentAgent,
        parent.id(),
        WakeStore.TriggerKind.CHILD_SETTLED,
        coalesceKey,
        YamlUtil.dumpJson(payloadMap),
        now,
        WakeStore.DEFAULT_MAX_ATTEMPTS);
  }

  private static void copyParentRuntimeMetadata(
      WakeStore wakes, String parentThreadId, LinkedHashMap<String, Object> target) {
    var prior = wakes.listByThread(parentThreadId);
    for (var i = prior.size() - 1; i >= 0; i--) {
      var parsed = WakeDispatch.parsePayload(prior.get(i).payloadJson());
      if (parsed.containsKey("runtime_kind") || parsed.containsKey("routine_id")) {
        for (var key : INHERITED_KEYS) {
          var value = parsed.get(key);
          if (value != null) {
            target.put(key, value);
          }
        }
        return;
      }
    }
  }

  private static String resolveParentAgent(ThreadStore.Thread parent) {
    if (!Strings.isBlank(parent.agent())) {
      return parent.agent();
    }
    return parent.agents().isEmpty() ? null : parent.agents().getFirst();
  }
}
