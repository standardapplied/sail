/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.PersonAuthMount;
import ai.singlr.sail.mainloop.WakeExecutor;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.ThreadStore;
import com.standardapplied.helios.core.common.SecretRegistry;
import com.standardapplied.helios.session.ResultMessage;
import java.time.Instant;
import java.util.Map;

/**
 * Pure static mapping, prompt context, budget/container derivation, and secret redaction helpers
 * backing {@link HeliosWakeExecutor}.
 */
final class HeliosOutcomeMapper {

  private static final long MICRO_USD_PER_CENT = 10_000L;

  private HeliosOutcomeMapper() {}

  static WakeExecutor.WakeOutcome mapResult(
      WakeExecutor.WakeContext context, ResultMessage result, SecretRegistry secrets) {
    var tokensIn = result.usage() == null ? 0L : result.usage().promptTokens();
    var tokensOut = result.usage() == null ? 0L : result.usage().outputTokens();
    var costMicro = result.cost() == null ? 0L : result.cost().microUsd();
    return switch (result) {
      case ResultMessage.Success success -> {
        var reply = filterReply(context, success.result());
        yield WakeExecutor.WakeOutcome.doneDirect(tokensIn, tokensOut, costMicro, "done", reply);
      }
      case ResultMessage.ErrorTransientStream transientErr ->
          WakeExecutor.WakeOutcome.transientFailure(
              redact(
                  secrets,
                  Strings.isBlank(transientErr.error().message())
                      ? "Transient provider stream error."
                      : transientErr.error().message()),
              tokensIn,
              tokensOut,
              costMicro);
      case ResultMessage.Cancelled cancelled ->
          WakeExecutor.WakeOutcome.transientFailure(
              redact(
                  secrets,
                  Strings.isBlank(cancelled.reason())
                      ? "Helios turn cancelled."
                      : cancelled.reason()),
              tokensIn,
              tokensOut,
              costMicro);
      case ResultMessage.ErrorMaxBudgetUsd budget ->
          WakeExecutor.WakeOutcome.hardFailure(
              "Budget cap exceeded (" + budget.cost().formatUsd() + ").",
              tokensIn,
              tokensOut,
              costMicro,
              "budget_exceeded");
      case ResultMessage.ErrorMaxTurns turns ->
          WakeExecutor.WakeOutcome.hardFailure(
              "Exceeded maximum turn limit (" + turns.turnsUsed() + ").",
              tokensIn,
              tokensOut,
              costMicro,
              "max_turns");
      case ResultMessage.ErrorMaxWallClock wall ->
          WakeExecutor.WakeOutcome.hardFailure(
              "Exceeded wall-clock limit (" + wall.duration() + ").",
              tokensIn,
              tokensOut,
              costMicro,
              "max_wall_clock");
      case ResultMessage.ErrorDuringExecution exec ->
          WakeExecutor.WakeOutcome.hardFailure(
              redact(
                  secrets,
                  Strings.isBlank(exec.error().message())
                      ? "Helios execution error."
                      : exec.error().message()),
              tokensIn,
              tokensOut,
              costMicro,
              "execution_error");
      case ResultMessage.Refusal refusal ->
          WakeExecutor.WakeOutcome.hardFailure(
              redact(
                  secrets,
                  Strings.isBlank(refusal.refusalText())
                      ? "Model refused request."
                      : refusal.refusalText()),
              tokensIn,
              tokensOut,
              costMicro,
              "refusal");
    };
  }

  static boolean isSilentOnNoop(WakeExecutor.WakeContext context) {
    return Boolean.TRUE.equals(context.payload().get("silent_on_noop"))
        || (context.routine() != null && context.routine().silentOnNoop());
  }

  static String filterReply(WakeExecutor.WakeContext context, String rawResult) {
    if (Strings.isBlank(rawResult)) {
      return null;
    }
    var trimmed = rawResult.trim();
    if (isSilentOnNoop(context)
        && ("NOOP".equalsIgnoreCase(trimmed) || "SILENT".equalsIgnoreCase(trimmed))) {
      return null;
    }
    return trimmed;
  }

  static String buildSystemPrompt(String basePrompt, WakeExecutor.WakeContext context) {
    return buildSystemPrompt(basePrompt, context, java.util.List.of());
  }

  static String buildSystemPrompt(
      String basePrompt,
      WakeExecutor.WakeContext context,
      java.util.List<ai.singlr.sail.capability.CapabilityTypes.Skill> skills) {
    var sb = new StringBuilder(basePrompt);
    if (skills != null && !skills.isEmpty()) {
      var appended = 0;
      var totalChars = 0;
      for (var skill : skills) {
        if (appended >= 16 || totalChars >= 65_536) {
          break;
        }
        var body = skill.contentMd();
        if (Strings.isBlank(body)) {
          continue;
        }
        if (appended == 0) {
          sb.append("\n\n## Workspace Skills");
        }
        var remaining = 65_536 - totalChars;
        var chunk = body.length() > remaining ? body.substring(0, remaining) : body;
        sb.append("\n\n### ")
            .append(skill.name())
            .append(" (")
            .append(skill.slug())
            .append(")\n\n");
        sb.append(chunk);
        totalChars += chunk.length();
        appended++;
      }
    }
    var instructions = stringField(context.payload(), "instructions_md", null);
    if (instructions == null && context.routine() != null) {
      instructions =
          Strings.isBlank(context.routine().instructionsMd())
              ? null
              : context.routine().instructionsMd().trim();
    }
    if (instructions != null) {
      sb.append("\n\n## Agent Instructions\n\n").append(instructions);
    }
    return sb.toString();
  }

  static String buildDynamicPrompt(WakeExecutor.WakeContext context, Instant now) {
    var thread = context.thread();
    return "Current UTC time: "
        + now
        + "\nThread ID: "
        + thread.id()
        + "\nThread title: "
        + thread.title()
        + "\nChannel ID: "
        + thread.channelId();
  }

  static String resolveModelSpec(WakeExecutor.WakeContext context) {
    var fromPayload = stringField(context.payload(), "model", null);
    return fromPayload != null ? fromPayload : context.wake().agentId();
  }

  static long resolveBudgetMicroUsd(WakeExecutor.WakeContext context) {
    var fromPayload = context.payload().get("max_budget_micro_usd");
    if (fromPayload instanceof Number number && number.longValue() > 0L) {
      return number.longValue();
    }
    if (context.routine() != null && context.routine().budgetCents() > 0L) {
      var cappedCents =
          Math.min(context.routine().budgetCents(), Long.MAX_VALUE / MICRO_USD_PER_CENT);
      return cappedCents * MICRO_USD_PER_CENT;
    }
    return 0L;
  }

  /**
   * Derives the thread's isolated running container strictly from {@code context.thread().computer}
   * (never trusting an arbitrary container name from wake payloads), refusing shared and template
   * containers.
   */
  static String resolveContainer(WakeExecutor.WakeContext context) {
    var computer = context.thread().computer();
    if (computer == null
        || computer.shared()
        || computer.state() != ComputerStore.State.RUNNING
        || Strings.isBlank(computer.project())
        || Strings.isBlank(computer.workspace())) {
      return null;
    }
    var name = computer.project() + "-" + computer.workspace();
    return PersonAuthMount.isTemplate(name) ? null : name;
  }

  static WakeExecutor.WakeOutcome unavailableContainerOutcome(ThreadStore.Computer computer) {
    if (computer.state() == ComputerStore.State.STARTING
        || computer.state() == ComputerStore.State.STOPPED) {
      return WakeExecutor.WakeOutcome.transientFailure(
          "Thread computer is not running (" + computer.state() + ").");
    }
    return WakeExecutor.WakeOutcome.hardFailure(
        "Thread workspace computer is unavailable for Helios execution.");
  }

  static String stringField(Map<String, Object> map, String key, String fallback) {
    var raw = map.get(key);
    return raw instanceof String text && !Strings.isBlank(text) ? text.trim() : fallback;
  }

  static String errorMessage(SecretRegistry secrets, Throwable failure, String fallback) {
    var raw = Strings.isBlank(failure.getMessage()) ? fallback : failure.getMessage();
    return redact(secrets, raw);
  }

  static String redact(SecretRegistry secrets, String text) {
    if (text == null || secrets == null || secrets.size() == 0) {
      return text;
    }
    return secrets.redactor().redact(text).text();
  }
}
