/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.StreamLog;
import com.sun.net.httpserver.HttpExchange;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * HTTP handlers for company-wide directory reads: {@code GET /v1/people} and {@code
 * /v1/company/agents}.
 */
final class CompanyEndpoints {

  private final FdeStore fdes;
  private final ChannelStore channels;
  private final StreamLog streamLog;

  CompanyEndpoints(FdeStore fdes, ChannelStore channels, StreamLog streamLog) {
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.channels = Objects.requireNonNull(channels, "channels");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
  }

  ApiResponse people(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var positioned = fdes.listActivePeople(streamLog);
    var items = positioned.value().stream().map(MessagingObjects::companyPersonObject).toList();
    return MessagingViews.positioned(Map.of("people", items), positioned.seq());
  }

  ApiResponse agents(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var positioned = channels.companyAgents(personId);
    var items = positioned.value().stream().map(MessagingObjects::companyAgentObject).toList();
    return MessagingViews.positioned(Map.of("agents", items), positioned.seq());
  }
}
