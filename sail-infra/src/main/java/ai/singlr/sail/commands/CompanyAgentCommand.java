/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.mainloop.CompanySocketClient;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.Callable;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Mixin;
import picocli.CommandLine.Option;
import picocli.CommandLine.ParentCommand;

/**
 * {@code sail company agent create ...} CLI subcommand for proposing persistent company agents /
 * proactive loops over {@code SAIL_COMPANY_SOCKET} (always gated by owner Inbox approval).
 */
@Command(
    name = "agent",
    description = "Propose and configure persistent company agents (routines/loops).",
    mixinStandardHelpOptions = true,
    exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
    exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR,
    subcommands = {
      CompanyAgentCommand.Create.class,
    })
final class CompanyAgentCommand implements Runnable {

  @ParentCommand CompanyCommand company;

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }

  /** Trigger and schedule flags grouped via PicoCLI {@link Mixin}. */
  static final class TriggerOptions {
    @Option(
        names = {"--schedule", "--cron"},
        paramLabel = "<cron>")
    String scheduleCron;

    @Option(names = "--timezone", paramLabel = "<tz>")
    String timezone;

    @Option(names = "--webhook")
    boolean webhook;

    @Option(names = "--event", paramLabel = "<thread.added|task.changed>")
    String eventType;

    @Option(names = "--event-channel", paramLabel = "<channel_id>")
    String eventChannelId;

    @Option(names = "--event-stage", paramLabel = "<stage>")
    String eventStage;

    @Option(names = "--precheck", paramLabel = "<cmd>")
    String precheckCommand;

    @Option(names = "--no-silent-on-noop")
    boolean noSilentOnNoop;

    @Option(names = "--disabled")
    boolean disabled;

    void appendTo(Map<String, Object> args) {
      putIfNonNull(args, "schedule_cron", scheduleCron);
      putIfNonNull(args, "timezone", timezone);
      if (webhook) {
        args.put("webhook", true);
      }
      putIfNonNull(args, "event_type", eventType);
      putIfNonNull(args, "event_channel_id", eventChannelId);
      putIfNonNull(args, "event_stage", eventStage);
      putIfNonNull(args, "precheck_command", precheckCommand);
      if (noSilentOnNoop) {
        args.put("silent_on_noop", false);
      }
      if (disabled) {
        args.put("enabled", false);
      }
    }
  }

  /** Runtime, thread mode, approval policy, and budget flags grouped via PicoCLI {@link Mixin}. */
  static final class ExecutionOptions {
    @Option(names = "--agent", paramLabel = "<harness>")
    String agent;

    @Option(names = "--runtime", paramLabel = "<harness|helios>")
    String runtime;

    @Option(names = "--model", paramLabel = "<model>")
    String model;

    @Option(names = "--thread-mode", paramLabel = "<new_thread|reuse_thread>")
    String threadMode;

    @Option(names = "--approval", paramLabel = "<auto|ask_blueprint|ask_outbound|ask_all>")
    String approvalPolicy;

    @Option(names = "--budget-cents", paramLabel = "<cents>")
    Long budgetCents;

    @Option(names = "--daily-budget-cents", paramLabel = "<cents>")
    Long dailyBudgetCents;

    void appendTo(Map<String, Object> args) {
      putIfNonNull(args, "agent", agent);
      putIfNonNull(args, "runtime", runtime);
      putIfNonNull(args, "model", model);
      putIfNonNull(args, "thread_mode", threadMode);
      putIfNonNull(args, "approval_policy", approvalPolicy);
      putIfNonNull(args, "budget_cents", budgetCents);
      putIfNonNull(args, "daily_budget_cents", dailyBudgetCents);
    }
  }

  @Command(
      name = "create",
      description = "Propose a new company agent / proactive loop (requires owner Inbox approval).",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Create implements Callable<Integer> {
    @ParentCommand private CompanyAgentCommand group;

    @Option(names = "--name", required = true, paramLabel = "<name>")
    private String name;

    @Option(names = "--prompt", paramLabel = "<text>")
    private String prompt;

    @Option(names = "--prompt-file", paramLabel = "<path>")
    private Path promptFile;

    @Option(names = "--slug", paramLabel = "<slug>")
    private String slug;

    @Option(names = "--description", paramLabel = "<text>")
    private String description;

    @Option(names = "--channel", paramLabel = "<channel_id>")
    private String channelId;

    @Option(names = "--instructions", paramLabel = "<markdown>")
    private String instructions;

    @Option(names = "--instructions-file", paramLabel = "<path>")
    private Path instructionsFile;

    @Mixin private final TriggerOptions triggers = new TriggerOptions();
    @Mixin private final ExecutionOptions execution = new ExecutionOptions();

    @Override
    public Integer call() throws IOException {
      var resolvedPrompt = resolveText(prompt, promptFile, "--prompt", "--prompt-file");
      if (resolvedPrompt == null || resolvedPrompt.isBlank()) {
        System.err.println("Error: either --prompt or --prompt-file is required.");
        return CompanySocketClient.EXIT_ERROR;
      }
      var resolvedInstructions =
          resolveText(instructions, instructionsFile, "--instructions", "--instructions-file");
      var args = new LinkedHashMap<String, Object>();
      args.put("name", name);
      args.put("prompt", resolvedPrompt);
      putIfNonNull(args, "slug", slug);
      putIfNonNull(args, "description", description);
      putIfNonNull(args, "channel_id", channelId);
      putIfNonNull(args, "instructions_md", resolvedInstructions);
      triggers.appendTo(args);
      execution.appendTo(args);
      return group.company.invoke("agent_create", args);
    }
  }

  private static final long MAX_TEXT_FILE_BYTES = 64L * 1024L;

  private static String resolveText(String inline, Path file, String inlineFlag, String fileFlag)
      throws IOException {
    if (inline != null && file != null) {
      throw new IllegalArgumentException(
          "Specify either " + inlineFlag + " or " + fileFlag + ", not both.");
    }
    if (file != null) {
      var size = Files.size(file);
      if (size > MAX_TEXT_FILE_BYTES) {
        throw new IllegalArgumentException(
            fileFlag + " exceeds maximum size of " + MAX_TEXT_FILE_BYTES + " bytes.");
      }
      return Files.readString(file, StandardCharsets.UTF_8);
    }
    return inline;
  }

  private static void putIfNonNull(Map<String, Object> map, String key, Object value) {
    if (value != null) {
      map.put(key, value);
    }
  }
}
