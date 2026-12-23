/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import java.util.LinkedHashSet;
import java.util.Objects;
import java.util.Set;

/**
 * Immutable host-bound authorization and policy context for one scoped company socket. Bound on the
 * Sail host per turn/container so zero credentials or tokens ever enter the sandbox.
 */
public record CompanyActionScope(
    String threadId,
    String channelId,
    String actingPersonId,
    String chatSessionId,
    ApprovalPolicy approvalPolicy,
    int spawnDepth,
    int maxChildrenPerRun,
    Set<String> allowedOwnedThreadIds,
    String agent,
    String routineId,
    String routineName,
    boolean personalConnectorsAllowed,
    boolean crossChannelAllowed) {

  /** Default per-run cap on child threads spawned by one agent run. */
  public static final int DEFAULT_MAX_CHILDREN_PER_RUN = 5;

  public CompanyActionScope {
    Strings.requireNonBlank(threadId, "threadId");
    Strings.requireNonBlank(channelId, "channelId");
    Strings.requireNonBlank(actingPersonId, "actingPersonId");
    Objects.requireNonNull(approvalPolicy, "approvalPolicy");
    if (spawnDepth < 0) {
      throw new IllegalArgumentException("spawnDepth must be non-negative: " + spawnDepth);
    }
    if (maxChildrenPerRun < 0) {
      throw new IllegalArgumentException(
          "maxChildrenPerRun must be non-negative: " + maxChildrenPerRun);
    }
    var owned = new LinkedHashSet<String>();
    owned.add(threadId);
    if (allowedOwnedThreadIds != null) {
      for (var id : allowedOwnedThreadIds) {
        if (id != null && !id.isBlank()) {
          owned.add(id);
        }
      }
    }
    allowedOwnedThreadIds = Set.copyOf(owned);
    agent = Strings.isBlank(agent) ? null : agent.trim();
    routineId = Strings.isBlank(routineId) ? null : routineId.trim();
    routineName = Strings.isBlank(routineName) ? null : routineName.trim();
  }

  public CompanyActionScope(
      String threadId,
      String channelId,
      String actingPersonId,
      String chatSessionId,
      ApprovalPolicy approvalPolicy,
      int spawnDepth,
      int maxChildrenPerRun,
      Set<String> allowedOwnedThreadIds,
      String agent,
      String routineId,
      String routineName,
      boolean personalConnectorsAllowed) {
    this(
        threadId,
        channelId,
        actingPersonId,
        chatSessionId,
        approvalPolicy,
        spawnDepth,
        maxChildrenPerRun,
        allowedOwnedThreadIds,
        agent,
        routineId,
        routineName,
        personalConnectorsAllowed,
        false);
  }

  public CompanyActionScope(
      String threadId,
      String channelId,
      String actingPersonId,
      String chatSessionId,
      ApprovalPolicy approvalPolicy,
      int spawnDepth,
      int maxChildrenPerRun,
      Set<String> allowedOwnedThreadIds,
      String agent,
      String routineId,
      String routineName) {
    this(
        threadId,
        channelId,
        actingPersonId,
        chatSessionId,
        approvalPolicy,
        spawnDepth,
        maxChildrenPerRun,
        allowedOwnedThreadIds,
        agent,
        routineId,
        routineName,
        true,
        false);
  }

  public CompanyActionScope(
      String threadId,
      String channelId,
      String actingPersonId,
      String chatSessionId,
      ApprovalPolicy approvalPolicy,
      int spawnDepth,
      int maxChildrenPerRun,
      Set<String> allowedOwnedThreadIds) {
    this(
        threadId,
        channelId,
        actingPersonId,
        chatSessionId,
        approvalPolicy,
        spawnDepth,
        maxChildrenPerRun,
        allowedOwnedThreadIds,
        null,
        null,
        null,
        true,
        false);
  }

  public CompanyActionScope(
      String threadId,
      String channelId,
      String actingPersonId,
      String chatSessionId,
      ApprovalPolicy approvalPolicy,
      int spawnDepth) {
    this(
        threadId,
        channelId,
        actingPersonId,
        chatSessionId,
        approvalPolicy,
        spawnDepth,
        DEFAULT_MAX_CHILDREN_PER_RUN,
        Set.of(threadId),
        null,
        null,
        null,
        true,
        false);
  }

  /** Whether {@code targetThreadId} is owned by this scope's initial ownership set. */
  public boolean ownsThread(String targetThreadId) {
    return targetThreadId != null && allowedOwnedThreadIds.contains(targetThreadId);
  }
}
