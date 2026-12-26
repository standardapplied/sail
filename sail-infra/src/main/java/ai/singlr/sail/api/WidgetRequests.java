/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.WidgetStateStore;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Pure request parsing and validation helpers shared by widget and artifact endpoints. */
final class WidgetRequests {

  private static final int MAX_ACTION_NAME_CHARS = 128;

  record WorkspaceOptions(
      String artifactId,
      ArtifactKinds.Kind kind,
      Map<String, Object> initialState,
      boolean resetState,
      boolean isUpdate,
      boolean isWidget) {}

  private WidgetRequests() {}

  static WorkspaceOptions parseWorkspaceOptions(Map<String, Object> body) {
    var artifactId = MessagingRequest.optionalString(body, "artifact_id");
    var kind = ArtifactsExport.parseKind(MessagingRequest.optionalString(body, "kind"));
    var initialState = optionalJsonObject(body.get("initial_state"), "initial_state");
    var resetState = optionalBoolean(body.get("reset_state"), "reset_state");
    var isUpdate = !Strings.isBlank(artifactId);
    if (isUpdate && kind != null && kind != ArtifactKinds.Kind.WIDGET) {
      throw new IllegalArgumentException("kind must be 'widget' when updating via artifact_id.");
    }
    if (!isUpdate && resetState) {
      throw new IllegalArgumentException(
          "reset_state is only valid when updating an existing widget via artifact_id.");
    }
    var isWidget = isUpdate || kind == ArtifactKinds.Kind.WIDGET;
    if (!isWidget && initialState != null) {
      throw new IllegalArgumentException("initial_state is only supported for widget artifacts.");
    }
    try {
      WidgetStateStore.validateState(initialState);
    } catch (WidgetStateStore.StateTooLargeException large) {
      throw new ApiException(ErrorCode.REQUEST_TOO_LARGE, large.getMessage());
    }
    return new WorkspaceOptions(artifactId, kind, initialState, resetState, isUpdate, isWidget);
  }

  @SuppressWarnings("unchecked")
  static Map<String, Object> optionalJsonObject(Object raw, String field) {
    if (raw == null) {
      return null;
    }
    if (!(raw instanceof Map<?, ?> map)) {
      throw new IllegalArgumentException(field + " must be a JSON object.");
    }
    return (Map<String, Object>) map;
  }

  static boolean optionalBoolean(Object raw, String field) {
    if (raw == null) {
      return false;
    }
    if (raw instanceof Boolean b) {
      return b;
    }
    throw new IllegalArgumentException(field + " must be a boolean.");
  }

  static Long optionalNonNegativeLong(Object raw, String field) {
    if (raw == null) {
      return null;
    }
    if (raw instanceof Integer || raw instanceof Long) {
      var value = ((Number) raw).longValue();
      if (value < 0L) {
        throw new IllegalArgumentException(field + " must be non-negative.");
      }
      return value;
    }
    throw new IllegalArgumentException(field + " must be an integer.");
  }

  static String requireActionName(String raw) {
    var trimmed = raw.strip();
    if (trimmed.isEmpty() || trimmed.length() > MAX_ACTION_NAME_CHARS) {
      throw new IllegalArgumentException("action must be between 1 and 128 characters.");
    }
    for (var i = 0; i < trimmed.length(); i++) {
      if (Character.isISOControl(trimmed.charAt(i))) {
        throw new IllegalArgumentException("action must not contain control characters.");
      }
    }
    return trimmed;
  }

  static ThreadMessages.ReplyWhen parseWhen(String raw) {
    if (Strings.isBlank(raw)) {
      return ThreadMessages.ReplyWhen.AFTER_THIS_STEP;
    }
    return ThreadMessages.ReplyWhen.of(raw.strip())
        .orElseThrow(
            () -> new IllegalArgumentException("when must be 'after_this_step' or 'now'."));
  }

  static List<String> optionalMentions(Object raw) {
    if (raw == null) {
      return List.of();
    }
    if (!(raw instanceof List<?> list) || !list.stream().allMatch(String.class::isInstance)) {
      throw new IllegalArgumentException("mentions must be a list of strings.");
    }
    return list.stream().map(String.class::cast).toList();
  }

  static void rejectUnknownFields(Map<String, Object> body, Set<String> allowed) {
    for (var key : body.keySet()) {
      if (!allowed.contains(key)) {
        throw new IllegalArgumentException("Unknown field '" + key + "'.");
      }
    }
  }
}
