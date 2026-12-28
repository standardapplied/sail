/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.mainloop.CompanySocketClient;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Base64;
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
      CompanyCommand.ArtifactGroup.class,
      CompanyCommand.WidgetGroup.class,
      CompanyKnowledgeCommand.class,
      CompanyAgentCommand.class,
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
    return invoke(action, args, CompanySocketClient.DEFAULT_TIMEOUT);
  }

  int invoke(String action, Map<String, Object> args, java.time.Duration timeout) {
    var result = callRaw(action, args, timeout);
    System.out.println(result.rawJson());
    return result.exitCode();
  }

  CompanySocketClient.CallResult callRaw(String action, Map<String, Object> args) {
    return callRaw(action, args, CompanySocketClient.DEFAULT_TIMEOUT);
  }

  CompanySocketClient.CallResult callRaw(
      String action, Map<String, Object> args, java.time.Duration timeout) {
    var target = CompanySocketClient.resolveSocketPath(socket, System::getenv);
    return CompanySocketClient.call(target, action, args, timeout);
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

    int invoke(String action, Map<String, Object> args, java.time.Duration timeout) {
      return parent.invoke(action, args, timeout);
    }

    CompanySocketClient.CallResult callRaw(String action, Map<String, Object> args) {
      return parent.callRaw(action, args);
    }

    CompanySocketClient.CallResult callRaw(
        String action, Map<String, Object> args, java.time.Duration timeout) {
      return parent.callRaw(action, args, timeout);
    }
  }

  @Command(
      name = "artifact",
      description = "Publish workspace files directly into the durable Sail Artifacts Library.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR,
      subcommands = {CompanyCommand.ArtifactPublish.class})
  static final class ArtifactGroup implements Runnable {

    @ParentCommand private CompanyCommand parent;

    @Override
    public void run() {
      CommandLine.usage(this, System.out);
    }

    int invoke(String action, Map<String, Object> args, java.time.Duration timeout) {
      return parent.invoke(action, args, timeout);
    }
  }

  @Command(
      name = "publish",
      description = "Stream a workspace file (up to 50 MiB) into the Sail Artifacts Library.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class ArtifactPublish implements Callable<Integer> {

    @ParentCommand private ArtifactGroup parent;

    @Parameters(
        index = "0",
        paramLabel = "<workspace_file>",
        description = "Workspace-relative file path to publish.")
    private String filePath;

    @Option(names = "--title", paramLabel = "<t>", description = "Optional display title.")
    private String title;

    @Option(
        names = "--kind",
        paramLabel = "<k>",
        description =
            "Optional kind: doc, sheet, slides, pdf, html, code, image, data, file, widget.")
    private String kind;

    @Option(
        names = "--scope",
        paramLabel = "<s>",
        description = "Optional visibility scope: thread (default), channel, company, person.")
    private String scope;

    @Option(
        names = "--artifact-id",
        paramLabel = "<id>",
        description = "Optional existing widget artifact id to update in place.")
    private String artifactId;

    @Option(
        names = "--state-file",
        paramLabel = "<json_file>",
        description = "Optional workspace-relative JSON file initializing a widget's state.")
    private String stateFile;

    @Option(
        names = "--reset-state",
        description = "Reset persisted widget state when updating an existing widget.")
    private boolean resetState;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("file_path", filePath);
      if (title != null) {
        args.put("title", title);
      }
      if (kind != null) {
        args.put("kind", kind);
      }
      if (scope != null) {
        args.put("scope", scope);
      }
      if (artifactId != null) {
        args.put("artifact_id", artifactId);
      }
      if (stateFile != null) {
        args.put("state_file", stateFile);
      }
      if (resetState) {
        args.put("reset_state", true);
      }
      return parent.invoke("artifact_publish", args, CompanySocketClient.UPLOAD_TIMEOUT);
    }
  }

  @Command(
      name = "widget",
      description = "Inspect persisted state of interactive HTML widgets.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR,
      subcommands = {CompanyCommand.WidgetState.class})
  static final class WidgetGroup implements Runnable {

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
      name = "state",
      description = "Read the current persisted JSON state of a visible widget artifact.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class WidgetState implements Callable<Integer> {

    @ParentCommand private WidgetGroup parent;

    @Parameters(index = "0", paramLabel = "<artifact_id>", description = "Widget artifact ID.")
    private String artifactId;

    @Override
    public Integer call() {
      return parent.invoke("widget_state", Map.of("artifact_id", artifactId));
    }
  }

  @Command(
      name = "call",
      description = "Call a tool on a visible connector (writes may require Inbox approval).",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class ConnectorCall implements Callable<Integer> {

    private static final int MAX_INPUT_FILE_BYTES = 40 * 1024;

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

    @Option(
        names = "--in",
        paramLabel = "<file>",
        description = "Optional local file (<= 40 KiB) to attach as content_base64 for uploads.")
    private Path inputFile;

    @Option(
        names = "--workspace-file",
        paramLabel = "<workspace_path>",
        description =
            "Optional workspace-relative file (up to 50 MiB) streamed by the host to drive.upload.")
    private String workspaceFile;

    @Option(
        names = "--artifact",
        paramLabel = "<artifact_id>",
        description =
            "Optional published artifact id (up to 50 MiB) streamed by the host to drive.upload.")
    private String artifactId;

    @Option(
        names = "--out",
        paramLabel = "<file>",
        description =
            "Optional local file path to write downloaded content_base64/content directly.")
    private Path outputFile;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("connector", connector);
      args.put("tool", tool);
      var uploadSources =
          (inputFile != null ? 1 : 0)
              + (workspaceFile != null ? 1 : 0)
              + (artifactId != null ? 1 : 0);
      if (uploadSources > 1) {
        return printCliError("Specify at most one of --in, --workspace-file, or --artifact.");
      }
      Map<String, Object> toolArgs = new LinkedHashMap<>();
      if (jsonArgs != null && !jsonArgs.isBlank()) {
        try {
          toolArgs.putAll(YamlUtil.parseMapStrict(jsonArgs));
        } catch (RuntimeException badJson) {
          return printCliError("Invalid --json arguments: " + badJson.getMessage());
        }
      }
      if (inputFile != null) {
        if (toolArgs.containsKey("content") || toolArgs.containsKey("content_base64")) {
          return printCliError("Cannot combine --in with 'content' or 'content_base64' in --json.");
        }
        try (var in = Files.newInputStream(inputFile)) {
          var bytes = in.readNBytes(MAX_INPUT_FILE_BYTES + 1);
          if (bytes.length > MAX_INPUT_FILE_BYTES) {
            return printCliError(
                "Input file exceeds maximum inline upload size of "
                    + MAX_INPUT_FILE_BYTES
                    + " bytes.");
          }
          toolArgs.put("content_base64", Base64.getEncoder().encodeToString(bytes));
        } catch (IOException readFailed) {
          return printCliError("Could not read --in file: " + readFailed.getMessage());
        }
      }
      if (workspaceFile != null) {
        args.put("file_path", workspaceFile);
      }
      if (artifactId != null) {
        args.put("artifact_id", artifactId);
      }
      if (!toolArgs.isEmpty()) {
        args.put("args", toolArgs);
      }
      var timeout =
          (workspaceFile != null || artifactId != null)
              ? CompanySocketClient.UPLOAD_TIMEOUT
              : CompanySocketClient.DEFAULT_TIMEOUT;
      if (outputFile == null) {
        return parent.invoke("connector_call", args, timeout);
      }
      var res = parent.callRaw("connector_call", args, timeout);
      if (!res.ok()) {
        System.out.println(res.rawJson());
        return res.exitCode();
      }
      return writeOutputAndPrint(res.rawJson());
    }

    @SuppressWarnings("unchecked")
    private int writeOutputAndPrint(String rawJson) {
      try {
        if (Files.isSymbolicLink(outputFile)) {
          return printCliError("Refusing to write --out through symbolic link: " + outputFile);
        }
        var parsed =
            new LinkedHashMap<>(
                YamlUtil.parseJsonLine(rawJson, CompanySocketClient.MAX_RESPONSE_BYTES));
        if (parsed.get("data") instanceof Map<?, ?> dataRaw
            && dataRaw.get("result") instanceof Map<?, ?> resultRaw) {
          var data = new LinkedHashMap<String, Object>((Map<String, Object>) dataRaw);
          var result = new LinkedHashMap<String, Object>((Map<String, Object>) resultRaw);
          byte[] bytes = null;
          if (result.get("content_base64") instanceof String b64) {
            bytes = Base64.getDecoder().decode(b64);
            result.remove("content_base64");
          } else if (result.get("content") instanceof String text) {
            bytes = text.getBytes(StandardCharsets.UTF_8);
            result.remove("content");
          }
          if (bytes != null) {
            var parentDir = outputFile.toAbsolutePath().getParent();
            if (parentDir != null) {
              Files.createDirectories(parentDir);
            }
            Files.write(outputFile, bytes);
            result.put("written_path", outputFile.toString());
            result.put("written_bytes", bytes.length);
            if (Boolean.TRUE.equals(result.get("truncated"))) {
              result.put("warning", "File content was truncated at host download limit.");
            }
            data.put("result", result);
            parsed.put("data", data);
            System.out.println(YamlUtil.dumpJson(parsed));
            return CompanySocketClient.EXIT_OK;
          }
        }
        System.out.println(rawJson);
        return CompanySocketClient.EXIT_OK;
      } catch (IOException | IllegalArgumentException writeFailed) {
        return printCliError("Could not write --out file: " + writeFailed.getMessage());
      }
    }

    private static int printCliError(String message) {
      System.out.println(
          YamlUtil.dumpJson(Map.of("ok", false, "status", "error", "error", message)));
      return CompanySocketClient.EXIT_ERROR;
    }
  }
}
