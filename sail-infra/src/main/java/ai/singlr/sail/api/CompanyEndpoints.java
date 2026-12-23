/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.VisibleCompanyAgents;
import com.sun.net.httpserver.HttpExchange;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * HTTP handlers for company-wide directory reads: {@code GET /v1/people} and {@code
 * /v1/company/agents}.
 */
final class CompanyEndpoints {

  private final Sqlite db;
  private final FdeStore fdes;
  private final ChannelStore channels;
  private final StreamLog streamLog;
  private final RunnerStore runners;
  private final boolean localComputers;
  private final PersonAuthStore personAuth;

  CompanyEndpoints(
      FdeStore fdes,
      ChannelStore channels,
      StreamLog streamLog,
      RunnerStore runners,
      boolean localComputers) {
    this(
        fdes.db(),
        fdes,
        channels,
        streamLog,
        runners,
        localComputers,
        PersonAuthStore.beside(fdes.db().path()));
  }

  CompanyEndpoints(
      Sqlite db,
      FdeStore fdes,
      ChannelStore channels,
      StreamLog streamLog,
      RunnerStore runners,
      boolean localComputers,
      PersonAuthStore personAuth) {
    this.db = Objects.requireNonNull(db, "db");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.channels = Objects.requireNonNull(channels, "channels");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.runners = Objects.requireNonNull(runners, "runners");
    this.localComputers = localComputers;
    this.personAuth = personAuth;
  }

  ApiResponse people(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var positioned = fdes.listActivePeople(streamLog);
    var items = positioned.value().stream().map(MessagingObjects::companyPersonObject).toList();
    return MessagingViews.positioned(Map.of("people", items), positioned.seq());
  }

  ApiResponse agents(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var positioned = VisibleCompanyAgents.snapshot(db, streamLog, personId);
    var snapshot = positioned.value();
    var harnesses = snapshot.harnesses().stream().map(ChannelStore.CompanyAgent::harness).toList();
    var effectiveAuth =
        !localComputers && !runners.listVisible(personId).value().isEmpty() ? null : personAuth;
    var authByHarness =
        AgentAuthStore.resolveAll(db, personId, harnesses, fdes.logins(), effectiveAuth);
    var items =
        snapshot.harnesses().stream()
            .map(
                agent ->
                    MessagingObjects.companyAgentObject(
                        agent,
                        authByHarness.getOrDefault(
                            agent.harness(), AgentAuthStore.Status.unknown())))
            .toList();
    var body = new LinkedHashMap<String, Object>();
    body.put("agents", items);
    if (!snapshot.companyAgents().isEmpty()) {
      body.put(
          "company_agents",
          snapshot.companyAgents().stream().map(VisibleCompanyAgents.Detail::toWire).toList());
    }
    return MessagingViews.positioned(body, positioned.seq());
  }
}
