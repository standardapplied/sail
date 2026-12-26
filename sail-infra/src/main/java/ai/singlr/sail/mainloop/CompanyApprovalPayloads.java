/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.ThreadStore;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Structured {@code approval} wire-payload builders for {@link SailCompanyActions} (K3a, K3b). */
final class CompanyApprovalPayloads {

  private CompanyApprovalPayloads() {}

  static Map<String, Object> postMessage(
      CompanyStores stores,
      CompanyActionScope scope,
      ThreadStore.Thread targetThread,
      String text,
      List<String> mentions) {
    var approval = base("post_message", scope);
    var channelName = channelName(stores, scope.actingPersonId(), targetThread.channelId());
    approval.put("target_channel_id", targetThread.channelId());
    if (channelName != null) {
      approval.put("target_channel_name", channelName);
    }
    approval.put("target_thread_id", targetThread.id());
    if (!Strings.isBlank(targetThread.title())) {
      approval.put("target_thread_title", targetThread.title());
    }
    approval.put("text", MessagingLimits.truncateChars(text, MessagingLimits.TEXT_MAX));
    if (mentions != null && !mentions.isEmpty()) {
      approval.put("mentions", List.copyOf(mentions));
    }
    if (!Strings.isBlank(scope.routineId()) && scope.approvalPolicy() != ApprovalPolicy.ASK_ALL) {
      var alwaysScope = new LinkedHashMap<String, Object>();
      alwaysScope.put("kind", "channel_outbound_post");
      alwaysScope.put("channel_id", targetThread.channelId());
      if (channelName != null) {
        alwaysScope.put("channel_name", channelName);
      }
      approval.put("always_allow_scope", alwaysScope);
    }
    return approval;
  }

  static Map<String, Object> spawnThread(
      CompanyStores stores,
      CompanyActionScope scope,
      String channelId,
      String title,
      String prompt,
      String childAgent) {
    var approval = base("spawn_thread", scope);
    var channelName = channelName(stores, scope.actingPersonId(), channelId);
    approval.put("target_channel_id", channelId);
    if (channelName != null) {
      approval.put("target_channel_name", channelName);
    }
    if (!Strings.isBlank(title)) {
      approval.put("target_thread_title", title);
    }
    if (!Strings.isBlank(prompt)) {
      approval.put("text", MessagingLimits.truncateChars(prompt, MessagingLimits.TEXT_MAX));
    }
    approval.put("spawn_plan", List.of(spawnPlanEntry(channelId, channelName, title, childAgent)));
    return approval;
  }

  static Map<String, Object> spawnPlan(
      CompanyActionScope scope, List<Map<String, Object>> planEntries) {
    var approval = base("spawn_plan", scope);
    approval.put("spawn_plan", List.copyOf(planEntries));
    return approval;
  }

  static Map<String, Object> taskSet(
      CompanyStores stores, CompanyActionScope scope, ThreadStore.Thread targetThread) {
    var approval = base("task_set", scope);
    var channelName = channelName(stores, scope.actingPersonId(), targetThread.channelId());
    approval.put("target_channel_id", targetThread.channelId());
    if (channelName != null) {
      approval.put("target_channel_name", channelName);
    }
    approval.put("target_thread_id", targetThread.id());
    if (!Strings.isBlank(targetThread.title())) {
      approval.put("target_thread_title", targetThread.title());
    }
    return approval;
  }

  static Map<String, Object> connectorCall(
      CompanyActionScope scope,
      ConnectorSummary connector,
      String tool,
      Map<String, Object> toolArgs,
      String filePath,
      String artifactId) {
    var approval = base("connector_call", scope);
    approval.put("connector_id", connector.id());
    approval.put("connector_slug", connector.slug());
    approval.put("connector_name", connector.name());
    approval.put("connector_scope", connector.scope().wire());
    approval.put("connector_provider", connector.provider().wire());
    if (connector.channelId() != null) {
      approval.put("target_channel_id", connector.channelId());
    }
    approval.put("tool", tool);
    if (filePath != null) {
      approval.put("file_path", filePath);
    }
    if (artifactId != null) {
      approval.put("artifact_id", artifactId);
    }
    if (toolArgs != null && !toolArgs.isEmpty()) {
      approval.put("args", truncatePreview(toolArgs));
    }
    return approval;
  }

  static Map<String, Object> artifactPublish(
      CompanyActionScope scope,
      String filePath,
      String title,
      String kind,
      String artifactScope,
      String artifactId,
      String stateFile,
      boolean resetState) {
    var approval = base("artifact_publish", scope);
    approval.put("file_path", filePath);
    if (title != null) {
      approval.put("title", title);
    }
    if (kind != null) {
      approval.put("kind", kind);
    }
    approval.put("artifact_scope", artifactScope);
    if (artifactId != null) {
      approval.put("artifact_id", artifactId);
    }
    if (stateFile != null) {
      approval.put("state_file", stateFile);
    }
    if (resetState) {
      approval.put("reset_state", true);
    }
    return approval;
  }

  static Map<String, Object> knowledgeMutation(
      CompanyActionScope scope,
      String action,
      String targetScope,
      String channelId,
      String path,
      String summary,
      String preview,
      boolean isProtected) {
    var approval = base(action, scope);
    approval.put("knowledge_scope", targetScope);
    if (channelId != null && !channelId.isEmpty()) {
      approval.put("target_channel_id", channelId);
    }
    approval.put("path", path);
    if (summary != null && !summary.isEmpty()) {
      approval.put("summary", truncatePreview(summary));
    }
    if (preview != null && !preview.isEmpty()) {
      approval.put("preview", truncatePreview(preview));
    }
    if (isProtected) {
      approval.put("protected", true);
    }
    return approval;
  }

  private static Object truncatePreview(Object value) {
    if (value instanceof String text) {
      return MessagingLimits.truncateChars(text, MessagingLimits.TEXT_MAX);
    }
    if (value instanceof Map<?, ?> map) {
      var copy = new LinkedHashMap<Object, Object>(map.size());
      map.forEach((k, v) -> copy.put(k, truncatePreview(v)));
      return copy;
    }
    if (value instanceof List<?> list) {
      return list.stream().map(CompanyApprovalPayloads::truncatePreview).toList();
    }
    return value;
  }

  static Map<String, Object> spawnPlanEntry(
      String channelId, String channelName, String title, String agent) {
    var entry = new LinkedHashMap<String, Object>();
    entry.put("title", title);
    entry.put("channel_id", channelId);
    if (channelName != null) {
      entry.put("channel_name", channelName);
    }
    if (!Strings.isBlank(agent)) {
      entry.put("agent", agent);
    }
    return entry;
  }

  static String channelName(CompanyStores stores, String personId, String channelId) {
    if (Strings.isBlank(channelId)) {
      return null;
    }
    try {
      return stores.channels().me(personId).value().channels().stream()
          .filter(ch -> ch.id().equals(channelId))
          .map(ch -> ch.name())
          .findFirst()
          .orElse(null);
    } catch (RuntimeException unavailable) {
      return null;
    }
  }

  private static LinkedHashMap<String, Object> base(String action, CompanyActionScope scope) {
    var approval = new LinkedHashMap<String, Object>();
    approval.put("action", action);
    if (!Strings.isBlank(scope.agent())) {
      approval.put("agent", scope.agent());
    }
    if (!Strings.isBlank(scope.routineId())) {
      approval.put("routine_id", scope.routineId());
    }
    if (!Strings.isBlank(scope.routineName())) {
      approval.put("routine_name", scope.routineName());
    }
    return approval;
  }
}
