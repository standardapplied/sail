/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.EnvironmentStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * HTTP handlers for a channel's Environment (V5a1), invoked through {@link
 * MessagingEndpoints#invoke} so they share its person resolution and refusal ladder: read by every
 * member, changed under the tag its writer read.
 */
final class EnvironmentEndpoints {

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
}
