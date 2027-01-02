/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.store.EnvironmentStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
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
  private static final String TEMPLATE_REMEDY =
      "Pass a template slug to assign, or null to detach the channel's template.";

  private final Environments environments;

  EnvironmentEndpoints(Environments environments) {
    this.environments = Objects.requireNonNull(environments, "environments");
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
      throw FieldsRefused.of(
          "template", "template is required (string slug or null).", TEMPLATE_REMEDY);
    }
    var raw = body.get("template");
    String slug;
    if (raw == null) {
      slug = null;
    } else if (raw instanceof String text && !text.isBlank()) {
      slug = text.trim();
    } else {
      throw FieldsRefused.of(
          "template", "template must be a non-blank template slug or null.", TEMPLATE_REMEDY);
    }
    var assigned = environments.assignTemplate(personId, params.get("channel"), slug);
    return MessagingViews.positioned(assigned.value(), assigned.seq());
  }
}
