/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.TemplateStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * HTTP handlers for a channel's Environment (V5a1) and template assignment, invoked through {@link
 * MessagingEndpoints#invoke} so they share its person resolution and refusal ladder: read by every
 * member, changed under the tag its writer read.
 */
final class EnvironmentEndpoints {

  private static final Set<String> ASSIGN_TEMPLATE_FIELDS = Set.of("template");

  private final Environments environments;
  private final TemplateStore templates;

  EnvironmentEndpoints(Environments environments, TemplateStore templates) {
    this.environments = Objects.requireNonNull(environments, "environments");
    this.templates = Objects.requireNonNull(templates, "templates");
  }

  ApiResponse read(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var read = environments.read(personId, params.get("channel"));
    return MessagingViews.positioned(read.value(), read.seq());
  }

  ApiResponse change(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var change =
        EnvironmentRequest.change(
            JsonBody.readMap(exchange), exchange.getRequestHeaders().getFirst("If-Match"));
    try {
      var changed = environments.change(personId, params.get("channel"), change);
      return MessagingViews.at(
          changed.setUp()
              ? ApiResponse.created(changed.environment())
              : ApiResponse.ok(changed.environment()),
          changed.seq());
    } catch (EnvironmentStore.Stale stale) {
      throw new ApiException(ErrorCode.PRECONDITION_FAILED, stale.getMessage());
    }
  }

  ApiResponse assignTemplate(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, ASSIGN_TEMPLATE_FIELDS);
    if (!body.containsKey("template")) {
      throw new IllegalArgumentException("template is required (string slug or null).");
    }
    var slug = MessagingRequest.optionalString(body, "template");
    var channelId = params.get("channel");
    var assigned = templates.assignChannel(personId, channelId, slug);
    if (assigned.value().changed()) {
      environments.named().channelAssigned(channelId);
    }
    var env = environments.read(personId, channelId);
    var payload = new LinkedHashMap<String, Object>();
    payload.put("channel_id", channelId);
    assigned.value().template().ifPresent(rec -> payload.put("template", rec.slug()));
    payload.put("environment", env.value());
    return MessagingViews.positioned(payload, env.seq());
  }
}
