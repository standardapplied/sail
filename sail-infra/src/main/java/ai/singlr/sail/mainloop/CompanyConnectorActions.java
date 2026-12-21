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
                                if (tool.alwaysGate()) {
                                  tm.put("always_gate", true);
                                }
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
      String workspaceContainer,
      Map<String, Object> args) {
    if (stores.connectors() == null) {
      return CompanyReadActions.error("Connectors are not enabled on this Sail host.");
    }
    var connectorRef = CompanyReadActions.requireString(args, "connector");
    var tool = CompanyReadActions.requireString(args, "tool");
    var filePath = CompanyReadActions.stringArg(args, "file_path", null);
    var artifactId = CompanyReadActions.stringArg(args, "artifact_id", null);
    if (filePath != null && artifactId != null) {
      return CompanyReadActions.error("Specify either 'file_path' or 'artifact_id', not both.");
    }
    if (filePath != null) {
      filePath = CompanyArtifactActions.requireSafeWorkspacePath(filePath);
    }
    if (artifactId != null) {
      if (stores.artifacts() == null) {
        return CompanyReadActions.error("Artifacts are not enabled on this Sail host.");
      }
      stores.artifacts().requireVisible(scope.actingPersonId(), artifactId);
    }
    Map<String, Object> toolArgs = Map.of();
    if (args.containsKey("args") && args.get("args") != null) {
      if (!(args.get("args") instanceof Map<?, ?> rawMap)) {
        return CompanyReadActions.error("Argument 'args' must be a JSON object.");
      }
      toolArgs = new LinkedHashMap<>((Map<String, Object>) rawMap);
    }
    var hasUploadSource = filePath != null || artifactId != null;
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
            .evaluateCall(
                record,
                tool,
                toolArgs,
                scope.approvalPolicy() == ApprovalPolicy.ASK_ALL,
                hasUploadSource);
    if (decision.policy() == ToolPolicy.DENY) {
      return CompanyReadActions.error(
          "Tool '"
              + tool
              + "' on connector '"
              + record.summary().qualifiedSlug()
              + "' is denied by policy.");
    }
    if (decision.policy() == ToolPolicy.ASK_INBOX) {
      var canonicalArgs =
          canonicalArgs(record.summary().id(), tool, toolArgs, filePath, artifactId);
      var approvalKey = SailCompanyActions.approvalKey("connector_call", canonicalArgs);
      if (!actions.consumeApprovedKey(approvalKey)) {
        var approval =
            CompanyApprovalPayloads.connectorCall(
                scope, record.summary(), tool, toolArgs, filePath, artifactId);
        return actions.gateWithInboxApproval(
            approvalKey,
            "connector_call",
            buildApprovalSummary(
                record.summary().name(),
                record.summary().qualifiedSlug(),
                tool,
                toolArgs,
                filePath,
                artifactId),
            canonicalArgs,
            approval);
      }
    }
    var result =
        CompanyArtifactActions.executeWithOptionalUpload(
            stores, scope, workspaceContainer, record, tool, toolArgs, filePath, artifactId);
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
      String connectorId,
      String tool,
      Map<String, Object> toolArgs,
      String filePath,
      String artifactId) {
    var canonical = new LinkedHashMap<String, Object>();
    canonical.put("connector_id", connectorId);
    canonical.put("tool", tool);
    canonical.put("args", toolArgs);
    if (filePath != null) {
      canonical.put("file_path", filePath);
    }
    if (artifactId != null) {
      canonical.put("artifact_id", artifactId);
    }
    return canonical;
  }

  private static String buildApprovalSummary(
      String name,
      String qualifiedSlug,
      String tool,
      Map<String, Object> toolArgs,
      String filePath,
      String artifactId) {
    var header = "'" + stripControls(name) + "' (" + stripControls(qualifiedSlug) + ")";
    return switch (tool) {
      case "request" -> {
        var method =
            toolArgs.get("method") instanceof String m
                ? m.trim().toUpperCase(java.util.Locale.ROOT)
                : null;
        var url = previewArg(toolArgs.get("url"), URL_PREVIEW_MAX);
        yield method != null && url != null
            ? "Approve connector " + header + " " + method + " " + url + "?"
            : "Approve connector " + header + " tool 'request'?";
      }
      case "gmail.send", "mail.send" -> mailApprovalSummary("Send email", header, toolArgs);
      case "gmail.draft", "mail.draft" ->
          mailApprovalSummary("Create email draft", header, toolArgs);
      case "calendar.create" -> calendarApprovalSummary(header, toolArgs);
      case "docs.create" ->
          "Create Google Doc via " + header + " — '" + previewArg(toolArgs.get("title"), 80) + "'?";
      case "docs.append" ->
          "Append text to Google Doc '"
              + previewArg(toolArgs.get("document_id"), 48)
              + "' via "
              + header
              + "?";
      case "sheets.write" -> sheetsApprovalSummary(header, toolArgs);
      case "excel.write_range" ->
          "Write Excel range '"
              + previewArg(toolArgs.get("worksheet"), 48)
              + "!"
              + previewArg(toolArgs.get("address"), 48)
              + "' on item '"
              + previewArg(toolArgs.get("item_id"), 48)
              + "' via "
              + header
              + "?";
      case "drive.upload" -> {
        var target =
            toolArgs.get("path") != null
                ? previewArg(toolArgs.get("path"), 96)
                : previewArg(toolArgs.get("name"), 96);
        var sourceDesc =
            filePath != null
                ? "workspace file '" + previewArg(filePath, 64) + "'"
                : (artifactId != null ? "artifact '" + previewArg(artifactId, 48) + "'" : "file");
        yield "Upload " + sourceDesc + " via " + header + " to '" + target + "'?";
      }
      default -> "Approve connector " + header + " tool '" + stripControls(tool) + "'?";
    };
  }

  private static String mailApprovalSummary(
      String verb, String header, Map<String, Object> toolArgs) {
    var sb = new StringBuilder();
    sb.append(verb)
        .append(" via ")
        .append(header)
        .append(" to ")
        .append(previewRecipients(toolArgs.get("to")));
    var cc = previewRecipients(toolArgs.get("cc"));
    if (!cc.isEmpty()) {
      sb.append(" [CC: ").append(cc).append(']');
    }
    var bcc = previewRecipients(toolArgs.get("bcc"));
    if (!bcc.isEmpty()) {
      sb.append(" [BCC: ").append(bcc).append(']');
    }
    sb.append(" — Subject: ").append(previewArg(toolArgs.get("subject"), 80)).append('?');
    return sb.toString();
  }

  private static String calendarApprovalSummary(String header, Map<String, Object> toolArgs) {
    var sb = new StringBuilder();
    sb.append("Create calendar event via ")
        .append(header)
        .append(" — '")
        .append(previewArg(toolArgs.get("summary"), 80))
        .append("' (")
        .append(previewArg(toolArgs.get("start"), 32))
        .append(" to ")
        .append(previewArg(toolArgs.get("end"), 32))
        .append(')');
    var attendees = previewRecipients(toolArgs.get("attendees"));
    if (!attendees.isEmpty()) {
      sb.append(" with ").append(attendees);
    }
    return sb.append('?').toString();
  }

  private static String sheetsApprovalSummary(String header, Map<String, Object> toolArgs) {
    var mode =
        toolArgs.get("mode") instanceof String m && !m.isBlank()
            ? stripControls(m.trim().toLowerCase(java.util.Locale.ROOT))
            : "overwrite";
    var inputOpt =
        toolArgs.get("value_input_option") instanceof String v
                && "USER_ENTERED".equalsIgnoreCase(v.trim())
            ? " [USER_ENTERED formulas]"
            : "";
    return "Write ("
        + mode
        + inputOpt
        + ") Google Sheet '"
        + previewArg(toolArgs.get("spreadsheet_id"), 48)
        + "' range '"
        + previewArg(toolArgs.get("range"), 64)
        + "' via "
        + header
        + "?";
  }

  private static String previewRecipients(Object raw) {
    if (raw instanceof String s) {
      return previewArg(s, 96);
    }
    if (raw instanceof java.util.List<?> list && !list.isEmpty()) {
      var joined =
          list.stream()
              .limit(5)
              .map(String::valueOf)
              .collect(java.util.stream.Collectors.joining(", "));
      var suffix = list.size() > 5 ? " (+" + (list.size() - 5) + " more)" : "";
      return previewArg(joined + suffix, 160);
    }
    return "";
  }

  private static String previewArg(Object raw, int max) {
    if (raw == null) {
      return "";
    }
    return MessagingLimits.truncateChars(stripControls(String.valueOf(raw).trim()), max);
  }

  private static String stripControls(String value) {
    if (value == null) {
      return "";
    }
    var sb = new StringBuilder(value.length());
    for (var i = 0; i < value.length(); i++) {
      var ch = value.charAt(i);
      var unsafe =
          ch < 0x20
              || ch == 0x7F
              || (ch >= 0x80 && ch <= 0x9F)
              || ch == 0x061C
              || ch == 0x200E
              || ch == 0x200F
              || (ch >= 0x200B && ch <= 0x200D)
              || ch == 0x2028
              || ch == 0x2029
              || (ch >= 0x202A && ch <= 0x202E)
              || (ch >= 0x2066 && ch <= 0x2069)
              || ch == 0xFEFF;
      if (!unsafe) {
        sb.append(ch);
      }
    }
    return sb.toString();
  }
}
