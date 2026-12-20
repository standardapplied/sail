/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.connector.ConnectorTypes.ToolEffect;
import ai.singlr.sail.store.MessagingLimits;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Host-side connector listing and policy-gated invocation bridged through {@link
 * SailCompanyActions}. Secrets remain strictly on the Sail host; write calls suspend via Sail Inbox
 * approval and resume with single-use approval keys.
 */
final class CompanyConnectorActions {

  private static final int URL_PREVIEW_MAX = 120;

  private CompanyConnectorActions() {}

  static Map<String, Object> listConnectors(CompanyStores stores, CompanyActionScope scope) {
    if (stores.connectors() == null) {
      return CompanyReadActions.ok(
          Map.of(
              "connectors",
              java.util.List.of(),
              "personal_connectors_allowed",
              scope.personalConnectorsAllowed()));
    }
    var visible =
        stores
            .connectors()
            .listVisible(
                scope.actingPersonId(), scope.channelId(), scope.personalConnectorsAllowed());
    var items =
        visible.stream()
            .map(
                entry -> {
                  var c = entry.summary();
                  var m = new LinkedHashMap<String, Object>();
                  m.put("id", c.id());
                  m.put("slug", c.slug());
                  m.put("qualified_slug", c.qualifiedSlug());
                  m.put("name", c.name());
                  m.put("scope", c.scope().wire());
                  if (c.channelId() != null) {
                    m.put("channel_id", c.channelId());
                  }
                  m.put("provider", c.provider().wire());
                  if (c.accountEmail() != null) {
                    m.put("account_email", c.accountEmail());
                  }
                  m.put("status", c.status().wire());
                  m.put(
                      "tools",
                      entry.tools().stream()
                          .map(
                              tool -> {
                                var tm = new LinkedHashMap<String, Object>();
                                tm.put("name", tool.name());
                                tm.put("description", tool.description());
                                tm.put("default_effect", tool.defaultEffect().wire());
                                tm.put("parameters", tool.parameters());
                                return (Map<String, Object>) tm;
                              })
                          .toList());
                  return (Map<String, Object>) m;
                })
            .toList();
    return CompanyReadActions.ok(
        Map.of(
            "connectors", items, "personal_connectors_allowed", scope.personalConnectorsAllowed()));
  }

  @SuppressWarnings("unchecked")
  static Map<String, Object> callConnector(
      CompanyStores stores,
      CompanyActionScope scope,
      SailCompanyActions actions,
      Map<String, Object> args) {
    if (stores.connectors() == null) {
      return CompanyReadActions.error("Connectors are not enabled on this Sail host.");
    }
    var connectorRef = CompanyReadActions.requireString(args, "connector");
    var tool = CompanyReadActions.requireString(args, "tool");
    Map<String, Object> toolArgs = Map.of();
    if (args.containsKey("args") && args.get("args") != null) {
      if (!(args.get("args") instanceof Map<?, ?> rawMap)) {
        return CompanyReadActions.error("Argument 'args' must be a JSON object.");
      }
      toolArgs = new LinkedHashMap<>((Map<String, Object>) rawMap);
    }
    var record =
        stores
            .connectors()
            .resolveVisible(
                scope.actingPersonId(),
                scope.channelId(),
                scope.personalConnectorsAllowed(),
                connectorRef);
    var decision =
        stores
            .connectors()
            .evaluateCall(record, tool, toolArgs, scope.approvalPolicy() == ApprovalPolicy.ASK_ALL);
    if (decision.policy() == ToolPolicy.DENY) {
      return CompanyReadActions.error(
          "Tool '"
              + tool
              + "' on connector '"
              + record.summary().qualifiedSlug()
              + "' is denied by policy.");
    }
    if (decision.policy() == ToolPolicy.ASK_INBOX) {
      var canonicalArgs = canonicalArgs(record.summary().id(), tool, toolArgs);
      var approvalKey = SailCompanyActions.approvalKey("connector_call", canonicalArgs);
      if (!actions.consumeApprovedKey(approvalKey)) {
        var approval =
            CompanyApprovalPayloads.connectorCall(scope, record.summary(), tool, toolArgs);
        return actions.gateWithInboxApproval(
            approvalKey,
            "connector_call",
            buildApprovalSummary(
                record.summary().name(), record.summary().qualifiedSlug(), tool, toolArgs),
            canonicalArgs,
            approval);
      }
    }
    var result = stores.connectors().call(record, tool, toolArgs);
    if (result.effect() == ToolEffect.WRITE) {
      actions.markSideEffect();
    }
    var data = new LinkedHashMap<String, Object>();
    data.put("connector_id", result.connector().id());
    data.put("connector_slug", result.connector().slug());
    data.put("qualified_slug", result.connector().qualifiedSlug());
    data.put("scope", result.connector().scope().wire());
    data.put("provider", result.connector().provider().wire());
    data.put("tool", result.tool());
    data.put("effect", result.effect().wire());
    data.put("result", result.output());
    return CompanyReadActions.ok(data);
  }

  private static Map<String, Object> canonicalArgs(
      String connectorId, String tool, Map<String, Object> toolArgs) {
    var canonical = new LinkedHashMap<String, Object>();
    canonical.put("connector_id", connectorId);
    canonical.put("tool", tool);
    canonical.put("args", toolArgs);
    return canonical;
  }

  private static String buildApprovalSummary(
      String name, String qualifiedSlug, String tool, Map<String, Object> toolArgs) {
    var method =
        toolArgs.get("method") instanceof String m
            ? m.trim().toUpperCase(java.util.Locale.ROOT)
            : null;
    var url =
        toolArgs.get("url") instanceof String u
            ? MessagingLimits.truncateChars(stripControls(u.trim()), URL_PREVIEW_MAX)
            : null;
    if (method != null && url != null) {
      return "Approve connector '" + name + "' (" + qualifiedSlug + ") " + method + " " + url + "?";
    }
    return "Approve connector '" + name + "' (" + qualifiedSlug + ") tool '" + tool + "'?";
  }

  private static String stripControls(String value) {
    var sb = new StringBuilder(value.length());
    for (var i = 0; i < value.length(); i++) {
      var ch = value.charAt(i);
      if (ch >= 0x20 && ch != 0x7F) {
        sb.append(ch);
      }
    }
    return sb.toString();
  }
}
