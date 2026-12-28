/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.mainloop.CompanyAgentProposal.Proposal;
import ai.singlr.sail.routine.RoutineCreateValidation;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CreatedRoutine;
import ai.singlr.sail.routine.RoutineTypes.CreatedTrigger;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Conversational company agent / proactive loop creation ({@code agent_create} / {@code sail
 * company agent create}): ALWAYS gates persistence behind an owner Inbox approval card (even under
 * {@link ApprovalPolicy#AUTO}) showing 100% of executable fields without truncation, and atomically
 * creates the routine plus optional event trigger in one SQLite transaction once approved.
 */
final class CompanyAgentActions {

  private CompanyAgentActions() {}

  static Map<String, Object> create(
      CompanyStores stores,
      CompanyActionScope scope,
      SailCompanyActions host,
      Map<String, Object> args) {
    if (stores.routines() == null) {
      return CompanyReadActions.error("Company agent creation is not configured on this server.");
    }
    var proposal = CompanyAgentProposal.parseAndValidate(stores, scope, args);
    var canonical = canonicalArgs(proposal);
    var approvalKey = SailCompanyActions.approvalKey("agent_create", canonical);
    if (!host.consumeApprovedKey(approvalKey)) {
      var approval = approvalPayload(stores, scope, proposal);
      var summary = buildSummary(stores, scope, proposal);
      return host.gateWithInboxApproval(approvalKey, "agent_create", summary, canonical, approval);
    }

    var isAdmin = CompanyKnowledgeActions.isActingAdmin(stores, scope);
    var created =
        RoutineCreateValidation.createWithTrigger(
                stores.routines(),
                stores.triggers(),
                scope.actingPersonId(),
                proposal.routine(),
                proposal.eventTrigger(),
                isAdmin)
            .value();
    host.markSideEffect();
    return createdResponse(created.routine(), created.trigger());
  }

  private static Map<String, Object> canonicalArgs(Proposal proposal) {
    var v = proposal.validated();
    var vt = proposal.validatedTrigger();
    var map = new LinkedHashMap<String, Object>();
    map.put("slug", v.slug());
    map.put("name", v.name());
    map.put("description", v.description());
    map.put("enabled", v.enabled());
    map.put("channel_id", v.channelId());
    map.put("agent", v.agent());
    map.put("runtime_kind", v.runtimeKind().wire());
    map.put("model", emptyIfNull(v.model()));
    map.put("prompt", v.prompt());
    map.put("instructions_md", emptyIfNull(v.instructionsMd()));
    map.put("thread_mode", v.threadMode().wire());
    map.put("approval_policy", v.policy().wire());
    map.put("budget_cents", v.budgetCents());
    map.put("daily_budget_cents", v.dailyBudgetCents());
    map.put("trigger_kind", v.triggerKind().wire());
    map.put("schedule_cron", emptyIfNull(v.scheduleCron()));
    map.put("timezone", v.timezone().getId());
    map.put("precheck_command", emptyIfNull(v.precheckCommand()));
    map.put("silent_on_noop", v.silentOnNoop());
    map.put("event_type", vt == null ? "" : emptyIfNull(vt.eventType()));
    map.put("event_channel_id", vt == null ? "" : emptyIfNull(vt.eventChannelId()));
    map.put("event_stage", vt == null ? "" : emptyIfNull(vt.eventStage()));
    return map;
  }

  private static Map<String, Object> approvalPayload(
      CompanyStores stores, CompanyActionScope scope, Proposal proposal) {
    var v = proposal.validated();
    var vt = proposal.validatedTrigger();
    var approval = CompanyApprovalPayloads.base("agent_create", scope);
    var channelName =
        CompanyApprovalPayloads.channelName(stores, scope.actingPersonId(), v.channelId());
    approval.put("target_channel_id", v.channelId());
    putNonBlank(approval, "target_channel_name", channelName);
    approval.put("slug", v.slug());
    approval.put("name", v.name());
    putNonBlank(approval, "description", v.description());
    approval.put("agent", v.agent());
    approval.put("runtime_kind", v.runtimeKind().wire());
    putNonBlank(approval, "model", v.model());
    approval.put("thread_mode", v.threadMode().wire());
    approval.put("trigger_kind", v.triggerKind().wire());
    putNonBlank(approval, "schedule_cron", v.scheduleCron());
    approval.put("timezone", v.timezone().getId());
    if (vt != null) {
      putNonBlank(approval, "event_type", vt.eventType());
      putNonBlank(approval, "event_channel_id", vt.eventChannelId());
      putNonBlank(approval, "event_stage", vt.eventStage());
    }
    approval.put("approval_policy", v.policy().wire());
    approval.put("budget_cents", v.budgetCents());
    putPositive(approval, "daily_budget_cents", v.dailyBudgetCents());
    putNonBlank(approval, "precheck_command", v.precheckCommand());
    approval.put("silent_on_noop", v.silentOnNoop());
    approval.put("enabled", v.enabled());
    putNonBlank(approval, "instructions_md", v.instructionsMd());
    // Prompt and instructions_md are already validated <= MessagingLimits.TEXT_MAX before gating,
    // so what the owner sees on the Inbox approval card is 100% of what gets persisted.
    approval.put("text", v.prompt());
    return approval;
  }

  private static String buildSummary(
      CompanyStores stores, CompanyActionScope scope, Proposal proposal) {
    var v = proposal.validated();
    var vt = proposal.validatedTrigger();
    var channelName =
        CompanyApprovalPayloads.channelName(stores, scope.actingPersonId(), v.channelId());
    var channelLabel = channelName == null ? v.channelId() : "#" + channelName;
    var details = new ArrayList<String>();
    var triggerDesc =
        switch (v.triggerKind()) {
          case SCHEDULE -> "schedule: " + v.scheduleCron() + " " + v.timezone().getId();
          case WEBHOOK -> "webhook";
          case MANUAL -> "manual";
        };
    if (vt != null) {
      var evPart =
          Strings.isBlank(vt.eventStage())
              ? "event: " + vt.eventType()
              : "event: " + vt.eventType() + " (" + vt.eventStage() + ")";
      triggerDesc = v.triggerKind() == TriggerKind.MANUAL ? evPart : triggerDesc + ", " + evPart;
    }
    details.add(triggerDesc);
    if (v.policy() == ApprovalPolicy.AUTO) {
      details.add("approval: auto");
    }
    if (v.precheckCommand() != null) {
      details.add("precheck: " + v.precheckCommand());
    }
    if (v.budgetCents() != CompanyAgentProposal.DEFAULT_BUDGET_CENTS) {
      details.add("budget: " + v.budgetCents() + "c");
    }
    return "Approve creating company agent '"
        + v.name()
        + "' (@"
        + v.slug()
        + ") in "
        + channelLabel
        + " ("
        + String.join("; ", details)
        + ")?";
  }

  private static Map<String, Object> createdResponse(
      CreatedRoutine created, CreatedTrigger createdTrigger) {
    var r = created.routine();
    var data = new LinkedHashMap<String, Object>();
    data.put("id", r.id());
    data.put("slug", r.slug());
    data.put("name", r.name());
    putNonBlank(data, "description", r.description());
    data.put("channel_id", r.channelId());
    data.put("agent", r.agent());
    data.put("runtime_kind", r.runtimeKind().wire());
    putNonBlank(data, "model", r.model());
    putNonBlank(data, "instructions_md", r.instructionsMd());
    data.put("thread_mode", r.threadMode().wire());
    putNonBlank(data, "thread_id", r.threadId());
    data.put("trigger_kind", r.triggerKind().wire());
    putNonBlank(data, "schedule_cron", r.scheduleCron());
    data.put("timezone", r.timezone());
    data.put("approval_policy", r.approvalPolicy().wire());
    data.put("budget_cents", r.budgetCents());
    putPositive(data, "daily_budget_cents", r.dailyBudgetCents());
    putNonBlank(data, "precheck_command", r.precheckCommand());
    data.put("silent_on_noop", r.silentOnNoop());
    data.put("enabled", r.enabled());
    // Never return plaintext webhook_secret into the sandbox / LLM context; owners rotate/view
    // webhook secrets directly over authenticated HTTPS in the Agents UI.
    data.put("has_webhook_secret", r.hasWebhookSecret());
    if (createdTrigger != null) {
      data.put("trigger_id", createdTrigger.trigger().id());
      putNonBlank(data, "event_type", createdTrigger.trigger().eventType());
      putNonBlank(data, "event_channel_id", createdTrigger.trigger().eventChannelId());
      putNonBlank(data, "event_stage", createdTrigger.trigger().eventStage());
    }
    return CompanyReadActions.ok(data);
  }

  private static String emptyIfNull(String value) {
    return value == null ? "" : value;
  }

  private static void putNonBlank(Map<String, Object> map, String key, String value) {
    if (!Strings.isBlank(value)) {
      map.put(key, value);
    }
  }

  private static void putPositive(Map<String, Object> map, String key, long value) {
    if (value > 0) {
      map.put(key, value);
    }
  }
}
