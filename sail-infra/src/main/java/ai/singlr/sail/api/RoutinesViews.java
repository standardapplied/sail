/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.routine.RoutineSummaries;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CloakMode;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.CreatedRoutine;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RoutineRun;
import ai.singlr.sail.routine.RoutineTypes.RoutineTrigger;
import ai.singlr.sail.routine.RoutineTypes.RunPage;
import ai.singlr.sail.routine.RoutineTypes.RuntimeKind;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.routine.RoutineTypes.UpdateSpec;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** JSON request parsers and wire serializers for {@link RoutinesRouter}. */
final class RoutinesViews {

  private static final Set<String> CREATE_FIELDS =
      Set.of(
          "slug",
          "name",
          "description",
          "enabled",
          "trigger_kind",
          "schedule_cron",
          "cron_expr",
          "timezone",
          "channel_id",
          "owner_id",
          "agent",
          "prompt",
          "thread_mode",
          "budget_cents",
          "approval_policy",
          "precheck_command",
          "silent_on_noop",
          "runtime_kind",
          "model",
          "cloak_mode",
          "instructions_md",
          "daily_budget_cents",
          "client_id");

  private static final Set<String> UPDATE_FIELDS =
      Set.of(
          "name",
          "description",
          "enabled",
          "trigger_kind",
          "schedule_cron",
          "cron_expr",
          "timezone",
          "channel_id",
          "owner_id",
          "agent",
          "prompt",
          "thread_mode",
          "budget_cents",
          "approval_policy",
          "precheck_command",
          "silent_on_noop",
          "runtime_kind",
          "model",
          "cloak_mode",
          "instructions_md",
          "daily_budget_cents",
          "expected_updated_at");

  private RoutinesViews() {}

  static CreateSpec parseCreate(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CREATE_FIELDS);
    return new CreateSpec(
        MessagingRequest.requireString(body, "slug"),
        MessagingRequest.requireString(body, "name"),
        MessagingRequest.optionalString(body, "description"),
        optionalBoolean(body, "enabled", true),
        parseTrigger(MessagingRequest.requireString(body, "trigger_kind")),
        optionalScheduleCron(body),
        MessagingRequest.optionalString(body, "timezone"),
        MessagingRequest.requireString(body, "channel_id"),
        MessagingRequest.optionalString(body, "owner_id"),
        MessagingRequest.requireString(body, "agent"),
        MessagingRequest.requireString(body, "prompt"),
        parseThreadMode(MessagingRequest.optionalString(body, "thread_mode")),
        optionalLong(body, "budget_cents", 500L),
        parseApproval(MessagingRequest.optionalString(body, "approval_policy")),
        MessagingRequest.optionalString(body, "precheck_command"),
        optionalNullableBoolean(body, "silent_on_noop"),
        parseRuntimeKind(MessagingRequest.optionalString(body, "runtime_kind")),
        MessagingRequest.optionalString(body, "model"),
        parseCloakMode(MessagingRequest.optionalString(body, "cloak_mode")),
        MessagingRequest.optionalString(body, "instructions_md"),
        optionalNullableLong(body, "daily_budget_cents"),
        MessagingRequest.optionalString(body, "client_id"));
  }

  static UpdateSpec parseUpdate(Map<String, Object> body, Instant expectedUpdatedAt) {
    MessagingRequest.rejectUnknown(body, UPDATE_FIELDS);
    var budget =
        body.containsKey("budget_cents") && body.get("budget_cents") == null
            ? Long.valueOf(0L)
            : optionalNullableLong(body, "budget_cents");
    var dailyBudget =
        body.containsKey("daily_budget_cents") && body.get("daily_budget_cents") == null
            ? Long.valueOf(0L)
            : optionalNullableLong(body, "daily_budget_cents");
    return new UpdateSpec(
        MessagingRequest.optionalString(body, "name"),
        MessagingRequest.optionalString(body, "description"),
        optionalNullableBoolean(body, "enabled"),
        parseOptionalTrigger(MessagingRequest.optionalString(body, "trigger_kind")),
        optionalScheduleCron(body),
        MessagingRequest.optionalString(body, "timezone"),
        MessagingRequest.optionalString(body, "channel_id"),
        MessagingRequest.optionalString(body, "owner_id"),
        MessagingRequest.optionalString(body, "agent"),
        MessagingRequest.optionalString(body, "prompt"),
        parseThreadMode(MessagingRequest.optionalString(body, "thread_mode")),
        budget,
        parseApproval(MessagingRequest.optionalString(body, "approval_policy")),
        MessagingRequest.optionalString(body, "precheck_command"),
        optionalNullableBoolean(body, "silent_on_noop"),
        parseRuntimeKind(MessagingRequest.optionalString(body, "runtime_kind")),
        MessagingRequest.optionalString(body, "model"),
        parseCloakMode(MessagingRequest.optionalString(body, "cloak_mode")),
        MessagingRequest.optionalString(body, "instructions_md"),
        dailyBudget,
        expectedUpdatedAt);
  }

  static ApiResponse listSummaryResponse(List<RoutineSummaries.Summary> summaries) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("routines", summaries.stream().map(RoutinesViews::summaryMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse summaryResponse(RoutineSummaries.Summary summary) {
    var body = new LinkedHashMap<String, Object>(summaryMap(summary));
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return ApiResponse.ok(body);
  }

  static ApiResponse createdResponse(CreatedRoutine created) {
    var body = routineMap(created.routine());
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    if (created.webhookSecret() != null) {
      body.put("webhook_secret", created.webhookSecret());
    }
    return created.created() ? ApiResponse.created(body) : ApiResponse.ok(body);
  }

  static ApiResponse routineResponse(Routine routine) {
    var body = routineMap(routine);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return ApiResponse.ok(body);
  }

  static ApiResponse runResponse(RoutineRun run, String threadId) {
    var body = runMap(run);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    if (threadId != null) {
      body.put("thread_id", threadId);
    }
    return new ApiResponse(202, body);
  }

  static ApiResponse runsResponse(RunPage page) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("runs", page.runs().stream().map(RoutinesViews::runMap).toList());
    page.next().ifPresent(next -> body.put("next", next));
    return ApiResponse.ok(body);
  }

  static Map<String, Object> summaryMap(RoutineSummaries.Summary summary) {
    var map = routineMap(summary.routine(), summary.triggers(), summary.dailySpentCents());
    map.put(
        "next_run_at",
        summary.effectiveNextRunAt() == null
            ? null
            : DateTimeUtils.format(summary.effectiveNextRunAt()));
    if (summary.lastRun() != null) {
      var lastRun = new LinkedHashMap<String, Object>();
      lastRun.put("status", summary.lastRun().status());
      lastRun.put("at", DateTimeUtils.format(summary.lastRun().at()));
      map.put("last_run", lastRun);
    }
    return map;
  }

  static Map<String, Object> routineMap(
      Routine r, List<RoutineTrigger> triggers, long dailySpentCents) {
    var map = routineMap(r);
    if (dailySpentCents > 0L) {
      map.put("daily_spent_cents", dailySpentCents);
    }
    if (triggers != null && !triggers.isEmpty()) {
      map.put("triggers", triggers.stream().map(RoutineTriggerViews::triggerMap).toList());
    }
    return map;
  }

  static Map<String, Object> routineMap(Routine r) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", r.id());
    map.put("slug", r.slug());
    map.put("name", r.name());
    map.put("description", r.description());
    map.put("enabled", r.enabled());
    map.put("trigger_kind", r.triggerKind().wire());
    map.put("schedule_cron", r.scheduleCron());
    map.put("timezone", r.timezone());
    map.put("has_webhook_secret", r.hasWebhookSecret());
    map.put("channel_id", r.channelId());
    if (r.channelName() != null && !r.channelName().isBlank()) {
      map.put("channel_name", r.channelName());
    }
    map.put("owner_id", r.ownerId());
    map.put("agent", r.agent());
    map.put("prompt", r.prompt());
    map.put("thread_mode", r.threadMode().wire());
    map.put("thread_id", r.threadId());
    map.put("budget_cents", r.budgetCents());
    map.put("approval_policy", r.approvalPolicy().wire());
    map.put(
        "next_run_at",
        !r.enabled() || r.nextRunAt() == null ? null : DateTimeUtils.format(r.nextRunAt()));
    map.put("last_run_at", r.lastRunAt() == null ? null : DateTimeUtils.format(r.lastRunAt()));
    map.put("created_by", r.createdBy());
    if (r.updatedBy() != null && !r.updatedBy().isBlank()) {
      map.put("updated_by", r.updatedBy());
    }
    if (r.updatedByName() != null && !r.updatedByName().isBlank()) {
      map.put("updated_by_name", r.updatedByName());
    }
    map.put("created_at", DateTimeUtils.format(r.createdAt()));
    map.put("updated_at", DateTimeUtils.format(r.updatedAt()));
    if (r.precheckCommand() != null) {
      map.put("precheck_command", r.precheckCommand());
    }
    if (!r.silentOnNoop()) {
      map.put("silent_on_noop", false);
    }
    if (r.consecutiveFailures() > 0) {
      map.put("consecutive_failures", r.consecutiveFailures());
    }
    if (r.pausedReason() != null) {
      map.put("paused_reason", r.pausedReason());
    }
    if (r.pausedAt() != null) {
      map.put("paused_at", DateTimeUtils.format(r.pausedAt()));
    }
    if (r.pausedBy() != null && !r.pausedBy().isBlank()) {
      map.put("paused_by", r.pausedBy());
    }
    if (r.runtimeKind() != RuntimeKind.HARNESS) {
      map.put("runtime_kind", r.runtimeKind().wire());
    }
    if (r.model() != null) {
      map.put("model", r.model());
    }
    if (r.cloakMode() != CloakMode.INHERIT) {
      map.put("cloak_mode", r.cloakMode().wire());
    }
    if (r.instructionsMd() != null) {
      map.put("instructions_md", r.instructionsMd());
    }
    if (r.dailyBudgetCents() > 0L) {
      map.put("daily_budget_cents", r.dailyBudgetCents());
    }
    return map;
  }

  static Map<String, Object> runMap(RoutineRun run) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", run.id());
    map.put("routine_id", run.routineId());
    map.put("trigger_source", run.triggerSource());
    map.put("thread_id", run.threadId());
    map.put("status", run.status().wire());
    if (run.billingSource() != null) {
      map.put("billing_source", run.billingSource());
    }
    if (!"subscription".equals(run.billingSource())) {
      map.put("cost_cents", run.costCents());
    }
    map.put("summary", run.summary());
    map.put("error", run.error());
    map.put("started_at", DateTimeUtils.format(run.startedAt()));
    map.put("ended_at", run.endedAt() == null ? null : DateTimeUtils.format(run.endedAt()));
    return map;
  }

  private static String optionalScheduleCron(Map<String, Object> body) {
    var canonical = MessagingRequest.optionalString(body, "schedule_cron");
    var alias = MessagingRequest.optionalString(body, "cron_expr");
    if (canonical != null && alias != null && !canonical.equals(alias)) {
      throw FieldsRefused.of(
          "schedule_cron",
          "schedule_cron and cron_expr must match when both are provided.",
          "Send only schedule_cron.");
    }
    return canonical != null ? canonical : alias;
  }

  private static TriggerKind parseTrigger(String raw) {
    return TriggerKind.of(raw)
        .orElseThrow(
            () ->
                FieldsRefused.of(
                    "trigger_kind",
                    "trigger_kind must be \"schedule\", \"webhook\", or \"manual\".",
                    "Choose 'schedule', 'webhook', or 'manual'."));
  }

  private static TriggerKind parseOptionalTrigger(String raw) {
    return raw == null ? null : parseTrigger(raw);
  }

  private static ThreadMode parseThreadMode(String raw) {
    if (raw == null) {
      return null;
    }
    return ThreadMode.of(raw)
        .orElseThrow(
            () ->
                FieldsRefused.of(
                    "thread_mode",
                    "thread_mode must be \"new_thread\" or \"reuse_thread\".",
                    "Choose 'new_thread' or 'reuse_thread'."));
  }

  private static ApprovalPolicy parseApproval(String raw) {
    if (raw == null) {
      return null;
    }
    return ApprovalPolicy.of(raw)
        .orElseThrow(
            () ->
                FieldsRefused.of(
                    "approval_policy",
                    "approval_policy must be \"auto\", \"ask_blueprint\", \"ask_outbound\", or"
                        + " \"ask_all\".",
                    "Choose 'auto', 'ask_blueprint', 'ask_outbound', or 'ask_all'."));
  }

  private static RuntimeKind parseRuntimeKind(String raw) {
    if (raw == null) {
      return null;
    }
    return RuntimeKind.of(raw)
        .orElseThrow(
            () ->
                FieldsRefused.of(
                    "runtime_kind",
                    "runtime_kind must be \"harness\" or \"helios\".",
                    "Choose 'harness' or 'helios'."));
  }

  private static CloakMode parseCloakMode(String raw) {
    if (raw == null) {
      return null;
    }
    return CloakMode.of(raw)
        .orElseThrow(
            () ->
                FieldsRefused.of(
                    "cloak_mode",
                    "cloak_mode must be \"inherit\", \"on\", or \"off\".",
                    "Choose 'inherit', 'on', or 'off'."));
  }

  private static boolean optionalBoolean(Map<String, Object> body, String field, boolean fallback) {
    var parsed = optionalNullableBoolean(body, field);
    return parsed != null ? parsed : fallback;
  }

  private static Boolean optionalNullableBoolean(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return null;
    }
    if (!(raw instanceof Boolean value)) {
      throw new IllegalArgumentException(field + " must be true or false.");
    }
    return value;
  }

  private static long optionalLong(Map<String, Object> body, String field, long fallback) {
    var parsed = optionalNullableLong(body, field);
    return parsed != null ? parsed : fallback;
  }

  private static Long optionalNullableLong(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return null;
    }
    if (raw instanceof Integer || raw instanceof Long) {
      return ((Number) raw).longValue();
    }
    throw new IllegalArgumentException(field + " must be an integer.");
  }
}
