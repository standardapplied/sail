/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.VisibleCompanyAgents;
import com.sun.net.httpserver.HttpExchange;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * HTTP handlers for company-wide directory reads ({@code GET /v1/people}, {@code
 * /v1/company/agents}) and auth-enriched channel member listings ({@code GET
 * /v1/channels/{c}/members}).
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
    var callerHarnesses = new LinkedHashSet<String>();
    for (var agent : snapshot.harnesses()) {
      callerHarnesses.add(agent.harness());
    }
    var ownerHarnesses = new HashMap<String, Set<String>>();
    for (var routine : snapshot.companyAgents()) {
      if (routine.harness() != null) {
        callerHarnesses.add(routine.harness());
        addOwnerHarness(ownerHarnesses, personId, routine.ownerId(), routine.harness());
      }
    }
    var resolved = resolveAuth(personId, callerHarnesses, ownerHarnesses);
    var items =
        snapshot.harnesses().stream()
            .map(
                agent ->
                    MessagingObjects.companyAgentObject(
                        agent, resolved.callerStatus(agent.harness())))
            .toList();
    var body = new LinkedHashMap<String, Object>();
    body.put("agents", items);
    if (!snapshot.companyAgents().isEmpty()) {
      body.put(
          "company_agents",
          snapshot.companyAgents().stream()
              .map(routine -> encodeAgent(personId, routine, resolved))
              .toList());
    }
    return MessagingViews.positioned(body, positioned.seq());
  }

  ApiResponse agent(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var positioned =
        VisibleCompanyAgents.findVisibleDetail(db, streamLog, personId, params.get("id"));
    var routine = positioned.value().orElseThrow(MessagingNotFoundException::routine);
    var callerHarnesses = new LinkedHashSet<String>();
    var ownerHarnesses = new HashMap<String, Set<String>>();
    if (routine.harness() != null) {
      callerHarnesses.add(routine.harness());
      addOwnerHarness(ownerHarnesses, personId, routine.ownerId(), routine.harness());
    }
    var resolved =
        callerHarnesses.isEmpty()
            ? ResolvedAuth.EMPTY
            : resolveAuth(personId, callerHarnesses, ownerHarnesses);
    return MessagingViews.positioned(encodeAgent(personId, routine, resolved), positioned.seq());
  }

  private static Map<String, Object> encodeAgent(
      String personId, VisibleCompanyAgents.Detail routine, ResolvedAuth resolved) {
    return routine.toWire(
        routine.harness() == null ? null : resolved.callerStatus(routine.harness()),
        resolved.ownerStatus(personId, routine.ownerId(), routine.harness()),
        resolved.needsSignInBy(personId, routine.ownerId(), routine.harness()));
  }

  ApiResponse members(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var positioned = channels.members(personId, params.get("channel"));
    var members = positioned.value();
    var callerHarnesses = new LinkedHashSet<String>();
    var ownerHarnesses = new HashMap<String, Set<String>>();
    for (var member : members) {
      if (member.kind() == ChannelStore.MemberKind.COMPANY_AGENT && member.harness() != null) {
        callerHarnesses.add(member.harness());
        addOwnerHarness(ownerHarnesses, personId, member.ownerId(), member.harness());
      }
    }
    var resolved =
        callerHarnesses.isEmpty()
            ? ResolvedAuth.EMPTY
            : resolveAuth(personId, callerHarnesses, ownerHarnesses);
    var encoded =
        members.stream()
            .map(
                member -> {
                  var map = MessagingObjects.memberObject(member);
                  if (member.kind() == ChannelStore.MemberKind.COMPANY_AGENT
                      && member.harness() != null) {
                    VisibleCompanyAgents.Detail.putHarnessAuth(
                        map,
                        resolved.callerStatus(member.harness()),
                        resolved.needsSignInBy(personId, member.ownerId(), member.harness()),
                        member.ownerName());
                  }
                  return map;
                })
            .toList();
    return MessagingViews.positioned(Map.of("members", encoded), positioned.seq());
  }

  private ResolvedAuth resolveAuth(
      String personId, Set<String> callerHarnesses, Map<String, Set<String>> ownerHarnesses) {
    var callerAuth =
        AgentAuthStore.resolveAll(
            db, personId, List.copyOf(callerHarnesses), fdes.logins(), effectiveAuthFor(personId));
    var ownersAuth = new HashMap<String, Map<String, AgentAuthStore.Status>>();
    for (var entry : ownerHarnesses.entrySet()) {
      ownersAuth.put(
          entry.getKey(),
          AgentAuthStore.resolveAll(
              db,
              entry.getKey(),
              List.copyOf(entry.getValue()),
              fdes.logins(),
              effectiveAuthFor(entry.getKey())));
    }
    return new ResolvedAuth(callerAuth, ownersAuth);
  }

  private PersonAuthStore effectiveAuthFor(String targetPersonId) {
    return !localComputers && !runners.listVisible(targetPersonId).value().isEmpty()
        ? null
        : personAuth;
  }

  private static void addOwnerHarness(
      Map<String, Set<String>> ownerHarnesses, String personId, String ownerId, String harness) {
    if (ownerId != null && !ownerId.equals(personId)) {
      ownerHarnesses.computeIfAbsent(ownerId, ignored -> new LinkedHashSet<>()).add(harness);
    }
  }

  private record ResolvedAuth(
      Map<String, AgentAuthStore.Status> caller,
      Map<String, Map<String, AgentAuthStore.Status>> owners) {

    static final ResolvedAuth EMPTY = new ResolvedAuth(Map.of(), Map.of());

    AgentAuthStore.Status callerStatus(String harness) {
      return caller.getOrDefault(harness, AgentAuthStore.Status.unknown());
    }

    AgentAuthStore.Status ownerStatus(String callerId, String ownerId, String harness) {
      if (harness == null || ownerId == null) {
        return null;
      }
      var ownerMap = ownerId.equals(callerId) ? caller : owners.getOrDefault(ownerId, Map.of());
      return ownerMap.getOrDefault(harness, AgentAuthStore.Status.unknown());
    }

    String needsSignInBy(String callerId, String ownerId, String harness) {
      var status = ownerStatus(callerId, ownerId, harness);
      return status != null && Boolean.FALSE.equals(status.signedIn()) ? ownerId : null;
    }
  }
}
