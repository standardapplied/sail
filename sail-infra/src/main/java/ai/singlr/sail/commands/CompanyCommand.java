/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.mainloop.CompanySocketClient;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Callable;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;
import picocli.CommandLine.ParentCommand;
import picocli.CommandLine.ScopeType;

/**
 * Scoped company actions executed over {@code SAIL_COMPANY_SOCKET} (default {@code
 * /run/sail/company.sock}). Prints one compact JSON line to stdout and exits {@code 0} on {@code
 * ok: true}, {@code 2} on {@code approval_required}, and {@code 1} on error/refusal.
 */
@Command(
    name = "company",
    description = "Interact with Sail channels, threads, tasks, and Inbox over the company socket.",
    mixinStandardHelpOptions = true,
    exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
    exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR,
    subcommands = {
      CompanyCommand.Channels.class,
      CompanyCommand.Threads.class,
      CompanyCommand.ThreadRead.class,
      CompanyCommand.Tasks.class,
      CompanyCommand.Inbox.class,
      CompanyCommand.Connectors.class,
      CompanyCommand.ConnectorGroup.class,
      CompanyCommand.Spawn.class,
      CompanyCommand.Post.class,
      CompanyCommand.TaskGroup.class,
      CompanyCommand.Ask.class,
    })
public final class CompanyCommand implements Runnable {

  @Option(
      names = "--socket",
      scope = ScopeType.INHERIT,
      paramLabel = "<path>",
      description =
          "Path to the host company Unix socket (overrides SAIL_COMPANY_SOCKET; default"
              + " /run/sail/company.sock).")
  private Path socket;

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }

  int invoke(String action, Map<String, Object> args) {
    var target = CompanySocketClient.resolveSocketPath(socket, System::getenv);
    var result = CompanySocketClient.call(target, action, args);
    System.out.println(result.rawJson());
    return result.exitCode();
  }

  @Command(
      name = "channels",
      description = "List channels accessible to the acting principal.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Channels implements Callable<Integer> {

    @ParentCommand private CompanyCommand parent;

    @Override
    public Integer call() {
      return parent.invoke("channels", Map.of());
    }
  }

  @Command(
      name = "threads",
      description = "List visible threads in a channel.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Threads implements Callable<Integer> {

    @ParentCommand private CompanyCommand parent;

    @Option(
        names = "--channel",
        paramLabel = "<id>",
        description = "Channel id (defaults to the current scope channel).")
    private String channel;

    @Option(names = "--limit", paramLabel = "<n>", description = "Maximum threads to return.")
    private Integer limit;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      if (channel != null) {
        args.put("channel_id", channel);
      }
      if (limit != null) {
        args.put("limit", limit);
      }
      return parent.invoke("threads", args);
    }
  }

  @Command(
      name = "thread",
      description = "Read a thread and its messages.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class ThreadRead implements Callable<Integer> {

    @ParentCommand private CompanyCommand parent;

    @Parameters(index = "0", paramLabel = "<thread_id>", description = "Thread id to read.")
    private String threadId;

    @Option(names = "--limit", paramLabel = "<n>", description = "Maximum messages to return.")
    private Integer limit;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("thread_id", threadId);
      if (limit != null) {
        args.put("limit", limit);
      }
      return parent.invoke("thread", args);
    }
  }

  @Command(
      name = "tasks",
      description = "List visible tasks across channels.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Tasks implements Callable<Integer> {

    @ParentCommand private CompanyCommand parent;

    @Option(names = "--mine", description = "Filter to tasks accountable to or claimed by you.")
    private boolean mine;

    @Option(names = "--stage", paramLabel = "<s>", description = "Filter tasks by stage.")
    private String stage;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("mine", mine);
      if (stage != null) {
        args.put("stage", stage);
      }
      return parent.invoke("tasks", args);
    }
  }

  @Command(
      name = "inbox",
      description = "List Inbox items for the acting principal.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Inbox implements Callable<Integer> {

    @ParentCommand private CompanyCommand parent;

    @Option(
        names = "--state",
        paramLabel = "<active|done>",
        description = "Inbox slice to read (active or done).")
    private String state;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      if (state != null) {
        args.put("state", state);
      }
      return parent.invoke("inbox", args);
    }
  }

  @Command(
      name = "spawn",
      description = "Spawn a child thread linked to the current thread.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Spawn implements Callable<Integer> {

    @ParentCommand private CompanyCommand parent;

    @Option(
        names = "--channel",
        paramLabel = "<id>",
        description = "Target channel id (defaults to current scope channel).")
    private String channel;

    @Option(names = "--title", required = true, paramLabel = "<t>", description = "Thread title.")
    private String title;

    @Option(
        names = "--prompt",
        required = true,
        paramLabel = "<p>",
        description = "Opening prompt/message for the spawned child thread.")
    private String prompt;

    @Option(names = "--agent", paramLabel = "<a>", description = "Optional agent slug or harness.")
    private String agent;

    @Option(names = "--runtime", paramLabel = "<r>", description = "Optional runtime override.")
    private String runtime;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      if (channel != null) {
        args.put("channel_id", channel);
      }
      args.put("title", title);
      args.put("prompt", prompt);
      if (agent != null) {
        args.put("agent", agent);
      }
      if (runtime != null) {
        args.put("runtime", runtime);
      }
      return parent.invoke("spawn_thread", args);
    }
  }

  @Command(
      name = "post",
      description = "Post a message to a thread (cross-thread posts may require Inbox approval).",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Post implements Callable<Integer> {

    @ParentCommand private CompanyCommand parent;

    @Parameters(index = "0", paramLabel = "<thread_id>", description = "Target thread id.")
    private String threadId;

    @Parameters(index = "1", paramLabel = "<text>", description = "Message body.")
    private String text;

    @Option(
        names = "--mention",
        paramLabel = "<id>",
        description = "Person or agent id to mention (repeatable).")
    private List<String> mentions = List.of();

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("thread_id", threadId);
      args.put("text", text);
      if (mentions != null && !mentions.isEmpty()) {
        args.put("mentions", mentions);
      }
      return parent.invoke("post_message", args);
    }
  }

  @Command(
      name = "task",
      description = "Manage tasks on threads.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR,
      subcommands = {CompanyCommand.TaskSet.class})
  static final class TaskGroup implements Runnable {

    @ParentCommand private CompanyCommand parent;

    @Override
    public void run() {
      CommandLine.usage(this, System.out);
    }

    int invoke(String action, Map<String, Object> args) {
      return parent.invoke(action, args);
    }
  }

  @Command(
      name = "set",
      description = "Create or update a thread's task card.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class TaskSet implements Callable<Integer> {

    @ParentCommand private TaskGroup parent;

    @Parameters(index = "0", paramLabel = "<thread_id>", description = "Target thread id.")
    private String threadId;

    @Option(names = "--stage", paramLabel = "<s>", description = "Task stage.")
    private String stage;

    @Option(names = "--accountable", paramLabel = "<id>", description = "Accountable person id.")
    private String accountable;

    @Option(names = "--needs", paramLabel = "<id>", description = "Person id the task waits on.")
    private String needs;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("thread_id", threadId);
      if (stage != null) {
        args.put("stage", stage);
      }
      if (accountable != null) {
        args.put("accountable", accountable);
      }
      if (needs != null) {
        args.put("needs", needs);
      }
      return parent.invoke("task_set", args);
    }
  }

  @Command(
      name = "ask",
      description = "Ask the acting owner a question in Sail Inbox.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Ask implements Callable<Integer> {

    @ParentCommand private CompanyCommand parent;

    @Parameters(index = "0", paramLabel = "<question>", description = "Question to ask the owner.")
    private String question;

    @Option(
        names = "--option",
        paramLabel = "<o>",
        description = "Optional answer choice label (repeatable).")
    private List<String> options = List.of();

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("question", question);
      if (options != null && !options.isEmpty()) {
        args.put("options", options);
      }
      return parent.invoke("ask", args);
    }
  }

  @Command(
      name = "connectors",
      description = "List visible org, channel, and personal connectors and their tools.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Connectors implements Callable<Integer> {

    @ParentCommand private CompanyCommand parent;

    @Override
    public Integer call() {
      return parent.invoke("connectors", Map.of());
    }
  }

  @Command(
      name = "connector",
      description = "Invoke host-brokered external connectors without container secrets.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR,
      subcommands = {CompanyCommand.ConnectorCall.class})
  static final class ConnectorGroup implements Runnable {

    @ParentCommand private CompanyCommand parent;

    @Override
    public void run() {
      CommandLine.usage(this, System.out);
    }

    int invoke(String action, Map<String, Object> args) {
      return parent.invoke(action, args);
    }
  }

  @Command(
      name = "call",
      description = "Call a tool on a visible connector (writes may require Inbox approval).",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class ConnectorCall implements Callable<Integer> {

    @ParentCommand private ConnectorGroup parent;

    @Parameters(
        index = "0",
        paramLabel = "<connector>",
        description = "Connector id, scope:slug, or unambiguous slug.")
    private String connector;

    @Parameters(index = "1", paramLabel = "<tool>", description = "Tool name to invoke.")
    private String tool;

    @Option(
        names = "--json",
        paramLabel = "<json>",
        description = "Optional JSON object of tool arguments.")
    private String jsonArgs;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("connector", connector);
      args.put("tool", tool);
      if (jsonArgs != null && !jsonArgs.isBlank()) {
        try {
          args.put("args", YamlUtil.parseMapStrict(jsonArgs));
        } catch (RuntimeException badJson) {
          System.out.println(
              YamlUtil.dumpJson(
                  Map.of(
                      "ok",
                      false,
                      "status",
                      "error",
                      "error",
                      "Invalid --json arguments: " + badJson.getMessage())));
          return CompanySocketClient.EXIT_ERROR;
        }
      }
      return parent.invoke("connector_call", args);
    }
  }
}
