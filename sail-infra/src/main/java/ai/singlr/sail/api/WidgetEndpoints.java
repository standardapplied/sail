/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.WidgetStateStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * HTTP endpoints for sandboxed interactive HTML widgets ({@link ArtifactKinds.Kind#WIDGET}):
 * persisted state reads/updates ({@code GET/PUT /v1/artifacts/{id}/state}) and structured thread
 * action callbacks ({@code POST /v1/artifacts/{id}:action}).
 */
final class WidgetEndpoints {

  private static final Set<String> STATE_PUT_FIELDS = Set.of("expected_version", "state", "patch");
  private static final Set<String> ACTION_FIELDS =
      Set.of("client_id", "action", "payload", "text", "when", "mentions");
  private static final int MAX_ACTION_PAYLOAD_BYTES = 16 * 1024;
  static final int MAX_STATE_BODY_BYTES = WidgetStateStore.MAX_STATE_BYTES + 16 * 1024;

  private final MessagingRouter.Stores stores;
  private final MessagingRouter.Turns turns;
  private final ArtifactStore artifacts;
  private final WidgetStateStore states;

  WidgetEndpoints(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      ArtifactStore artifacts,
      WidgetStateStore states) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turns = Objects.requireNonNull(turns, "turns");
    this.artifacts = Objects.requireNonNull(artifacts, "artifacts");
    this.states = Objects.requireNonNull(states, "states");
  }

  ApiResponse getState(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var found = states.get(personId, params.get("id"));
    return MessagingViews.positioned(found.value().toWire(), found.seq());
  }

  ApiResponse putState(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange, MAX_STATE_BODY_BYTES);
    WidgetRequests.rejectUnknownFields(body, STATE_PUT_FIELDS);
    if (body.containsKey("state") && body.get("state") == null) {
      throw new IllegalArgumentException("state must be a JSON object.");
    }
    if (body.containsKey("patch") && body.get("patch") == null) {
      throw new IllegalArgumentException("patch must be a JSON object.");
    }
    var expectedVersion =
        WidgetRequests.optionalNonNegativeLong(body.get("expected_version"), "expected_version");
    var replacement = WidgetRequests.optionalJsonObject(body.get("state"), "state");
    var patch = WidgetRequests.optionalJsonObject(body.get("patch"), "patch");
    try {
      var saved = states.put(personId, params.get("id"), expectedVersion, replacement, patch);
      return MessagingViews.positioned(saved.value().toWire(), saved.seq());
    } catch (WidgetStateStore.VersionConflictException conflict) {
      var current = conflict.current();
      var payload = new LinkedHashMap<String, Object>();
      payload.put(
          "error", new ApiError(ErrorCode.CONFLICT.code(), conflict.getMessage(), null).toMap());
      payload.put("version", current.version());
      payload.put("state", current.state());
      return new ApiResponse(409, ApiJson.withSchema(payload), Map.of(), null);
    } catch (WidgetStateStore.StateTooLargeException tooLarge) {
      throw new ApiException(ErrorCode.REQUEST_TOO_LARGE, tooLarge.getMessage());
    }
  }

  ApiResponse action(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    WidgetRequests.rejectUnknownFields(body, ACTION_FIELDS);
    var clientId = MessagingRequest.requireString(body, "client_id");
    var actionName =
        WidgetRequests.requireActionName(MessagingRequest.requireString(body, "action"));
    var rawPayload = WidgetRequests.optionalJsonObject(body.get("payload"), "payload");
    var payload = WidgetStateStore.validateJsonObject(rawPayload);
    var customText = MessagingRequest.optionalString(body, "text");
    var text = Strings.isBlank(customText) ? "Widget action: " + actionName : customText;
    var when = WidgetRequests.parseWhen(MessagingRequest.optionalString(body, "when"));
    var mentions = WidgetRequests.optionalMentions(body.get("mentions"));

    var artifact = artifacts.requireVisible(personId, params.get("id")).value();
    if (artifact.kind() != ArtifactKinds.Kind.WIDGET) {
      throw new IllegalArgumentException("Artifact '" + artifact.id() + "' is not a widget.");
    }
    if (Strings.isBlank(artifact.threadId())) {
      throw new IllegalArgumentException(
          "Only thread-attached widgets can send actions to a thread.");
    }
    var detail = new LinkedHashMap<String, Object>();
    detail.put("reason", "widget_action");
    detail.put("artifact_id", artifact.id());
    detail.put("action", actionName);
    if (payload != null) {
      var payloadJson = YamlUtil.dumpJson(payload);
      if (payloadJson.getBytes(StandardCharsets.UTF_8).length > MAX_ACTION_PAYLOAD_BYTES) {
        throw new IllegalArgumentException("Widget action payload exceeds 16 KiB.");
      }
      detail.put("payload", payload);
    }
    var detailJson = YamlUtil.dumpJson(detail);
    var posted =
        stores
            .channels()
            .flagged(
                personId,
                () ->
                    stores
                        .messages()
                        .postMessage(
                            personId,
                            artifact.threadId(),
                            clientId,
                            text,
                            when,
                            mentions,
                            List.of(),
                            detailJson),
                made -> made.value().threadId());
    var result = posted.answer();
    turns.posted(
        result.value().threadId(),
        personId,
        result.created() && when == ThreadMessages.ReplyWhen.NOW);
    return MessagingViews.message(posted);
  }
}
