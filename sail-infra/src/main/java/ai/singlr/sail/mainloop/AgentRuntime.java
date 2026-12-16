/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import java.nio.file.Path;
import java.util.List;

/**
 * Single dual-runtime execution seam shared identically by Helios Native ({@link
 * HeliosAgentRuntime}) and Subscription Harnesses ({@link HarnessAgentRuntime}).
 */
public interface AgentRuntime {

  RuntimeKind kind();

  RunResult execute(RunRequest request);

  enum Status {
    COMPLETED,
    WAITING_APPROVAL,
    FAILED
  }

  record RunRequest(
      String sessionId,
      String runId,
      String companyId,
      RuntimeKind.CompanyPolicy companyPolicy,
      RuntimeKind.AgentProfile agent,
      String threadId,
      String channelId,
      String prompt,
      Path workspaceDir,
      Path companySocketPath,
      Path companyCliDir,
      SailCompanyActions actions,
      Boolean threadCloakOverride,
      ColdTraceSessionStore traceStore) {}

  record RunResult(
      String runId,
      String sessionId,
      String traceId,
      Status status,
      String finalText,
      String pendingApprovalRequestId,
      Long pendingAskSeq,
      int tokensIn,
      int tokensOut,
      long costMicroUsd,
      long latencyMs,
      boolean cloaked,
      List<String> spawnedThreadIds) {

    public RunResult {
      spawnedThreadIds = spawnedThreadIds == null ? List.of() : List.copyOf(spawnedThreadIds);
    }
  }
}
