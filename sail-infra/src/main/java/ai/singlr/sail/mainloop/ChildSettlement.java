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
import java.util.Map;

/**
 * Shared helper enqueueing a coalesced {@link WakeStore.TriggerKind#CHILD_SETTLED} wake on a child
 * thread's parent when the parent channel is active and has an attached agent.
 */
final class ChildSettlement {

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
    var payload =
        YamlUtil.dumpJson(
            Map.of(
                "child_thread_id", child.id(),
                "parent_thread_id", parent.id(),
                "status", Strings.isBlank(status) ? "done" : status));
    wakes.enqueue(
        parentAgent,
        parent.id(),
        WakeStore.TriggerKind.CHILD_SETTLED,
        coalesceKey,
        payload,
        now,
        WakeStore.DEFAULT_MAX_ATTEMPTS);
  }

  private static String resolveParentAgent(ThreadStore.Thread parent) {
    if (!Strings.isBlank(parent.agent())) {
      return parent.agent();
    }
    return parent.agents().isEmpty() ? null : parent.agents().getFirst();
  }
}
