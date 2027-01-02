/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.routine.RoutineCreateValidation;
import ai.singlr.sail.routine.RoutineCreateValidation.ValidatedCreate;
import ai.singlr.sail.routine.RoutineTriggerValidation;
import ai.singlr.sail.routine.RoutineTriggerValidation.ValidatedTriggerCreate;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CloakMode;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.CreateTriggerSpec;
import ai.singlr.sail.routine.RoutineTypes.RuntimeKind;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.routine.RoutineTypes.TriggerRuleKind;
import ai.singlr.sail.store.MessagingLimits;
import java.math.BigDecimal;
import java.math.BigInteger;
import java.util.ArrayList;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * Parses and pre-validates {@code agent_create} arguments into a normalized {@link Proposal} before
 * human Inbox approval gating, rejecting unknown keys, non-integral budgets, and text exceeding
 * Inbox display bounds.
 */
final class CompanyAgentProposal {

  static final long DEFAULT_BUDGET_CENTS = 500L;
  private static final String DEFAULT_AGENT = "claude-code";
  private static final int MAX_SLUG_CHARS = 64;

  private static final Set<String> ALLOWED_ARGS =
      Set.of(
          "slug",
          "name",
          "description",
          "enabled",
          "channel_id",
          "agent",
          "runtime",
          "model",
          "prompt",
          "instructions_md",
          "thread_mode",
          "approval_policy",
          "budget_cents",
          "daily_budget_cents",
          "schedule_cron",
          "timezone",
          "webhook",
          "precheck_command",
          "silent_on_noop",
          "event_type",
          "event_channel_id",
          "event_stage");

  /** Validated routine creation proposal ready for canonical gating and atomic persistence. */
  record Proposal(
      CreateSpec routine,
      CreateTriggerSpec eventTrigger,
      ValidatedCreate validated,
      ValidatedTriggerCreate validatedTrigger) {}

  private CompanyAgentProposal() {}

  static Proposal parseAndValidate(
      CompanyStores stores, CompanyActionScope scope, Map<String, Object> args) {
    rejectUnknownArgs(args);
    var name = CompanyReadActions.requireString(args, "name").trim();
    var prompt =
        requireInboxBounded(CompanyReadActions.requireString(args, "prompt").trim(), "prompt");
    var rawSlug = CompanyReadActions.stringArg(args, "slug", null);
    var slug = Strings.isBlank(rawSlug) ? deriveSlug(name) : rawSlug.trim();
    var description = CompanyReadActions.stringArg(args, "description", "");
    var channelId =
        resolveChannel(stores, scope, CompanyReadActions.stringArg(args, "channel_id", null));
    var agent = requireHarness(CompanyReadActions.stringArg(args, "agent", DEFAULT_AGENT).trim());
    var runtimeKind =
        parseRuntimeKind(CompanyReadActions.stringArg(args, "runtime", "harness").trim());
    var model = CompanyReadActions.stringArg(args, "model", null);
    var instructionsMd = CompanyReadActions.stringArg(args, "instructions_md", null);
    if (instructionsMd != null) {
      requireInboxBounded(instructionsMd.trim(), "instructions_md");
    }
    var scheduleCron = CompanyReadActions.stringArg(args, "schedule_cron", null);
    var timezone = CompanyReadActions.stringArg(args, "timezone", "UTC");
    var triggerKind = resolveTriggerKind(scheduleCron, parseBoolArg(args, "webhook", false));
    var hasEventTrigger = !Strings.isBlank(CompanyReadActions.stringArg(args, "event_type", null));
    var defaultMode = hasEventTrigger ? ThreadMode.NEW_THREAD : ThreadMode.defaultFor(triggerKind);
    var threadMode =
        parseThreadMode(CompanyReadActions.stringArg(args, "thread_mode", null), defaultMode);
    var approvalPolicy =
        parseApprovalPolicy(CompanyReadActions.stringArg(args, "approval_policy", null));
    var budgetCents = parseLongArg(args, "budget_cents", DEFAULT_BUDGET_CENTS);
    var dailyBudgetCents = parseOptionalLongArg(args, "daily_budget_cents");
    var precheckCommand = CompanyReadActions.stringArg(args, "precheck_command", null);
    var silentOnNoop = parseBoolArg(args, "silent_on_noop", true);
    var enabled = parseBoolArg(args, "enabled", true);

    var routineSpec =
        new CreateSpec(
            slug,
            name,
            description,
            enabled,
            triggerKind,
            scheduleCron,
            timezone,
            channelId,
            scope.actingPersonId(),
            agent,
            prompt,
            threadMode,
            budgetCents,
            approvalPolicy,
            precheckCommand,
            silentOnNoop,
            runtimeKind,
            model,
            CloakMode.INHERIT,
            instructionsMd,
            dailyBudgetCents);

    var isAdmin = CompanyKnowledgeActions.isActingAdmin(stores, scope);
    var validated =
        RoutineCreateValidation.validateCreate(
            stores.routines(), scope.actingPersonId(), routineSpec, isAdmin);
    var eventTrigger = parseEventTrigger(stores, scope, args, validated, enabled);
    var validatedTrigger =
        eventTrigger == null
            ? null
            : RoutineTriggerValidation.validateCreate(
                stores.triggers(),
                scope.actingPersonId(),
                validated.ownerId(),
                validated.channelId(),
                eventTrigger);
    return new Proposal(routineSpec, eventTrigger, validated, validatedTrigger);
  }

  private static CreateTriggerSpec parseEventTrigger(
      CompanyStores stores,
      CompanyActionScope scope,
      Map<String, Object> args,
      ValidatedCreate validated,
      boolean enabled) {
    var eventType = CompanyReadActions.stringArg(args, "event_type", null);
    var eventChannelId = CompanyReadActions.stringArg(args, "event_channel_id", null);
    var eventStage = CompanyReadActions.stringArg(args, "event_stage", null);
    if (Strings.isBlank(eventType)
        && Strings.isBlank(eventChannelId)
        && Strings.isBlank(eventStage)) {
      return null;
    }
    if (stores.triggers() == null) {
      throw new IllegalStateException("Event triggers are not configured on this server.");
    }
    var targetEventChannel =
        Strings.isBlank(eventChannelId) ? validated.channelId() : eventChannelId.trim();
    requireAccessibleChannel(stores, scope, targetEventChannel);
    return new CreateTriggerSpec(
        TriggerRuleKind.EVENT,
        enabled,
        null,
        validated.timezone().getId(),
        eventType,
        targetEventChannel,
        eventStage,
        null,
        null);
  }

  private static String requireInboxBounded(String value, String field) {
    if (value.length() > MessagingLimits.TEXT_MAX) {
      throw new IllegalArgumentException(
          field + " must be at most " + MessagingLimits.TEXT_MAX + " characters for agent_create.");
    }
    return value;
  }

  private static String requireHarness(String agent) {
    if (!Harnesses.names().contains(agent)) {
      throw new IllegalArgumentException("Unknown harness agent '" + agent + "'.");
    }
    return agent;
  }

  private static TriggerKind resolveTriggerKind(String scheduleCron, boolean webhook) {
    if (!Strings.isBlank(scheduleCron) && webhook) {
      throw new IllegalArgumentException(
          "Specify either schedule_cron or webhook, not both on the primary trigger.");
    }
    if (!Strings.isBlank(scheduleCron)) {
      return TriggerKind.SCHEDULE;
    }
    return webhook ? TriggerKind.WEBHOOK : TriggerKind.MANUAL;
  }

  private static String resolveChannel(
      CompanyStores stores, CompanyActionScope scope, String rawChannelId) {
    var channelId = Strings.isBlank(rawChannelId) ? scope.channelId() : rawChannelId.trim();
    requireAccessibleChannel(stores, scope, channelId);
    return channelId;
  }

  private static void rejectUnknownArgs(Map<String, Object> args) {
    if (args == null || args.isEmpty()) {
      return;
    }
    var unknown = new ArrayList<String>();
    for (var key : args.keySet()) {
      if (!ALLOWED_ARGS.contains(key)) {
        unknown.add(key);
      }
    }
    if (!unknown.isEmpty()) {
      unknown.sort(String::compareTo);
      throw new IllegalArgumentException(
          "Unknown argument(s) for agent_create: " + String.join(", ", unknown));
    }
  }

  private static void requireAccessibleChannel(
      CompanyStores stores, CompanyActionScope scope, String channelId) {
    var crossChannel = !channelId.equals(scope.channelId());
    if ((crossChannel && !scope.crossChannelAllowed())
        || !CompanyReadActions.isChannelMember(stores, scope.actingPersonId(), channelId)) {
      throw new IllegalArgumentException("Channel not found or not accessible: " + channelId);
    }
  }

  static String deriveSlug(String name) {
    var lower = name.toLowerCase(Locale.ROOT);
    var sb = new StringBuilder(lower.length());
    var lastDash = true;
    for (var i = 0; i < lower.length(); i++) {
      var ch = lower.charAt(i);
      if ((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')) {
        sb.append(ch);
        lastDash = false;
      } else if (!lastDash) {
        sb.append('-');
        lastDash = true;
      }
    }
    var slug = stripTrailingDashes(sb.toString());
    if (slug.length() > MAX_SLUG_CHARS) {
      slug = stripTrailingDashes(slug.substring(0, MAX_SLUG_CHARS));
    }
    if (slug.isEmpty()) {
      throw new IllegalArgumentException(
          "Could not derive a valid slug from name; pass --slug explicitly.");
    }
    return slug;
  }

  private static String stripTrailingDashes(String value) {
    var end = value.length();
    while (end > 0 && value.charAt(end - 1) == '-') {
      end--;
    }
    return value.substring(0, end);
  }

  private static RuntimeKind parseRuntimeKind(String raw) {
    return RuntimeKind.of(raw)
        .orElseThrow(() -> new IllegalArgumentException("runtime must be 'harness' or 'helios'."));
  }

  private static ThreadMode parseThreadMode(String raw, ThreadMode fallback) {
    if (Strings.isBlank(raw)) {
      return fallback;
    }
    return ThreadMode.of(raw.trim())
        .orElseThrow(
            () ->
                new IllegalArgumentException(
                    "thread_mode must be 'new_thread' or 'reuse_thread'."));
  }

  private static ApprovalPolicy parseApprovalPolicy(String raw) {
    if (Strings.isBlank(raw)) {
      return ApprovalPolicy.ASK_OUTBOUND;
    }
    return ApprovalPolicy.of(raw.trim())
        .orElseThrow(
            () ->
                new IllegalArgumentException(
                    "approval_policy must be 'auto', 'ask_blueprint', 'ask_outbound', or 'ask_all'."));
  }

  private static long parseLongArg(Map<String, Object> args, String key, long fallback) {
    var parsed = parseOptionalLongArg(args, key);
    return parsed == null ? fallback : parsed;
  }

  private static Long parseOptionalLongArg(Map<String, Object> args, String key) {
    var raw = args.get(key);
    if (raw == null) {
      return null;
    }
    if (raw instanceof Byte
        || raw instanceof Short
        || raw instanceof Integer
        || raw instanceof Long) {
      return ((Number) raw).longValue();
    }
    if (raw instanceof BigInteger bi) {
      return exactLong(bi::longValueExact, key);
    }
    if (raw instanceof BigDecimal bd) {
      return exactLong(bd::longValueExact, key);
    }
    throw new IllegalArgumentException(key + " must be an exact integer.");
  }

  private static long exactLong(java.util.function.LongSupplier supplier, String key) {
    try {
      return supplier.getAsLong();
    } catch (ArithmeticException e) {
      throw new IllegalArgumentException(key + " must be an exact integer within range.", e);
    }
  }

  private static boolean parseBoolArg(Map<String, Object> args, String key, boolean fallback) {
    var raw = args.get(key);
    if (raw == null) {
      return fallback;
    }
    if (raw instanceof Boolean b) {
      return b;
    }
    throw new IllegalArgumentException(key + " must be true or false.");
  }
}
