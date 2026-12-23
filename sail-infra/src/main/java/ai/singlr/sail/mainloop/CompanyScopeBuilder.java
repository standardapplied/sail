/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadStore;
import java.util.Set;

/** Builds immutable per-turn {@link CompanyActionScope} instances for {@link CompanySocketHub}. */
final class CompanyScopeBuilder {

  private CompanyScopeBuilder() {}

  static CompanyActionScope build(
      CompanyStores stores, RoutineStore routines, ThreadStore.Thread thread, String sessionId) {
    var policy = ApprovalPolicy.ASK_OUTBOUND;
    String routineId = null;
    String routineName = null;
    RoutineTypes.ActiveRun activeRun = null;
    String agent = !Strings.isBlank(thread.turnAgent()) ? thread.turnAgent() : thread.agent();
    if (routines != null) {
      var foundRun = routines.activeRunForThread(thread.id());
      if (foundRun.isPresent()) {
        activeRun = foundRun.get();
        policy = mapPolicy(activeRun.approvalPolicy());
        routineId = activeRun.routineId();
        var found = routines.findById(routineId);
        if (found.isPresent()) {
          routineName = found.get().name();
          if (Strings.isBlank(agent)) {
            agent = found.get().agent();
          }
        }
      } else if (!Strings.isBlank(agent)) {
        var found = routines.findById(agent);
        if (found.isPresent()) {
          policy = mapPolicy(found.get().approvalPolicy());
          routineId = found.get().id();
          routineName = found.get().name();
        }
      }
    }
    var personalAllowed = isPersonalConnectorsAllowed(stores, thread, sessionId, activeRun);
    var crossChannelAllowed =
        thread.crossChannelScope() && thread.isPrivateOwnerOnly() && personalAllowed;
    return new CompanyActionScope(
        thread.id(),
        thread.channelId(),
        thread.ownerId(),
        sessionId,
        policy,
        thread.spawnDepth(),
        CompanyActionScope.DEFAULT_MAX_CHILDREN_PER_RUN,
        Set.of(thread.id()),
        agent,
        routineId,
        routineName,
        personalAllowed,
        crossChannelAllowed);
  }

  /**
   * Personal connectors are available only when the thread owner themselves is driving the turn:
   * owner-triggered ({@code schedule}/{@code manual}) routine runs, {@code direct = owner}
   * interactive threads, or {@code direct = participants} threads whose turn-driving human
   * message(s) were authored strictly by {@code thread.ownerId()}. External webhook/event routine
   * runs, non-owner prompts, and empty prompt history fail closed ({@code false}).
   */
  private static boolean isPersonalConnectorsAllowed(
      CompanyStores stores,
      ThreadStore.Thread thread,
      String sessionId,
      RoutineTypes.ActiveRun activeRun) {
    if (activeRun != null) {
      return activeRun.isOwnerTriggered(thread.ownerId());
    }
    if (thread.direct() == ThreadAgents.Direct.OWNER) {
      return true;
    }
    return stores.messages().isTurnDrivenSolelyByOwner(thread.id(), sessionId, thread.ownerId());
  }

  static ApprovalPolicy mapPolicy(RoutineTypes.ApprovalPolicy policy) {
    if (policy == null) {
      return ApprovalPolicy.ASK_OUTBOUND;
    }
    return switch (policy) {
      case AUTO -> ApprovalPolicy.AUTO;
      case ASK_BLUEPRINT -> ApprovalPolicy.ASK_BLUEPRINT;
      case ASK_OUTBOUND -> ApprovalPolicy.ASK_OUTBOUND;
      case ASK_ALL -> ApprovalPolicy.ASK_ALL;
    };
  }
}
