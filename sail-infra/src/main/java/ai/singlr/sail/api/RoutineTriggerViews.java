/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.routine.RoutineTypes.CreateTriggerSpec;
import ai.singlr.sail.routine.RoutineTypes.CreatedTrigger;
import ai.singlr.sail.routine.RoutineTypes.RoutineTrigger;
import ai.singlr.sail.routine.RoutineTypes.TriggerRuleKind;
import ai.singlr.sail.routine.RoutineTypes.UpdateTriggerSpec;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** JSON request parsers and wire serializers for attached routine triggers. */
final class RoutineTriggerViews {

  private static final Set<String> CREATE_FIELDS =
      Set.of(
          "kind",
          "enabled",
          "schedule_cron",
          "timezone",
          "event_type",
          "event_channel_id",
          "event_stage",
          "precheck_command",
          "prompt_override",
          "client_id");

  private static final Set<String> UPDATE_FIELDS =
      Set.of(
          "enabled",
          "schedule_cron",
          "timezone",
          "event_type",
          "event_channel_id",
          "event_stage",
          "precheck_command",
          "prompt_override");

  private RoutineTriggerViews() {}

  static CreateTriggerSpec parseCreate(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CREATE_FIELDS);
    var kind =
        TriggerRuleKind.of(MessagingRequest.requireString(body, "kind"))
            .orElseThrow(
                () ->
                    FieldsRefused.of(
                        "kind",
                        "kind must be \"schedule\", \"event\", \"webhook\", or \"manual\".",
                        "Choose 'schedule', 'event', 'webhook', or 'manual'."));
    var enabled = optionalBoolean(body, "enabled");
    return new CreateTriggerSpec(
        kind,
        enabled == null || enabled,
        MessagingRequest.optionalString(body, "schedule_cron"),
        MessagingRequest.optionalString(body, "timezone"),
        MessagingRequest.optionalString(body, "event_type"),
        MessagingRequest.optionalString(body, "event_channel_id"),
        MessagingRequest.optionalString(body, "event_stage"),
        MessagingRequest.optionalString(body, "precheck_command"),
        MessagingRequest.optionalString(body, "prompt_override"),
        MessagingRequest.optionalString(body, "client_id"));
  }

  static UpdateTriggerSpec parseUpdate(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, UPDATE_FIELDS);
    return new UpdateTriggerSpec(
        optionalBoolean(body, "enabled"),
        MessagingRequest.optionalString(body, "schedule_cron"),
        MessagingRequest.optionalString(body, "timezone"),
        MessagingRequest.optionalString(body, "event_type"),
        MessagingRequest.optionalString(body, "event_channel_id"),
        MessagingRequest.optionalString(body, "event_stage"),
        MessagingRequest.optionalString(body, "precheck_command"),
        MessagingRequest.optionalString(body, "prompt_override"),
        body.containsKey("event_stage") && body.get("event_stage") == null,
        body.containsKey("prompt_override") && body.get("prompt_override") == null);
  }

  static ApiResponse listResponse(List<RoutineTrigger> triggers) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("triggers", triggers.stream().map(RoutineTriggerViews::triggerMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse createdResponse(CreatedTrigger created) {
    var body = triggerMap(created.trigger());
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    if (created.webhookSecret() != null) {
      body.put("webhook_secret", created.webhookSecret());
    }
    return created.created() ? ApiResponse.created(body) : ApiResponse.ok(body);
  }

  static ApiResponse triggerResponse(RoutineTrigger trigger) {
    var body = triggerMap(trigger);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return ApiResponse.ok(body);
  }

  static Map<String, Object> triggerMap(RoutineTrigger t) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", t.id());
    map.put("routine_id", t.routineId());
    map.put("kind", t.kind().wire());
    map.put("enabled", t.enabled());
    if (t.scheduleCron() != null) {
      map.put("schedule_cron", t.scheduleCron());
      map.put("timezone", t.timezone());
    }
    if (t.nextRunAt() != null) {
      map.put("next_run_at", DateTimeUtils.format(t.nextRunAt()));
    }
    if (t.eventType() != null) {
      map.put("event_type", t.eventType());
    }
    if (t.eventChannelId() != null) {
      map.put("event_channel_id", t.eventChannelId());
    }
    if (t.eventStage() != null) {
      map.put("event_stage", t.eventStage());
    }
    if (t.hasWebhookSecret()) {
      map.put("has_webhook_secret", true);
    }
    if (t.precheckCommand() != null) {
      map.put("precheck_command", t.precheckCommand());
    }
    if (t.promptOverride() != null) {
      map.put("prompt_override", t.promptOverride());
    }
    map.put("created_at", DateTimeUtils.format(t.createdAt()));
    map.put("updated_at", DateTimeUtils.format(t.updatedAt()));
    return map;
  }

  private static Boolean optionalBoolean(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return null;
    }
    if (!(raw instanceof Boolean value)) {
      throw new IllegalArgumentException(field + " must be true or false.");
    }
    return value;
  }
}
