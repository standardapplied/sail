/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.mainloop.CompanySocketClient;
import ai.singlr.sail.store.KnowledgeAppendOps;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.Callable;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;
import picocli.CommandLine.ParentCommand;

/**
 * {@code sail company knowledge ...} CLI subcommands for reading, searching, grepping, editing, and
 * appending Sail Knowledge &amp; Shared Memory over {@code SAIL_COMPANY_SOCKET}.
 */
@Command(
    name = "knowledge",
    description =
        "Browse, search, grep, read, edit, and append shared company/channel/personal memory.",
    mixinStandardHelpOptions = true,
    exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
    exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR,
    subcommands = {
      CompanyKnowledgeCommand.Glob.class,
      CompanyKnowledgeCommand.Grep.class,
      CompanyKnowledgeCommand.Search.class,
      CompanyKnowledgeCommand.Read.class,
      CompanyKnowledgeCommand.Write.class,
      CompanyKnowledgeCommand.Edit.class,
      CompanyKnowledgeCommand.Append.class,
    })
final class CompanyKnowledgeCommand implements Runnable {

  @ParentCommand CompanyCommand company;

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }

  @Command(
      name = "glob",
      description = "List or glob visible knowledge files.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Glob implements Callable<Integer> {
    @ParentCommand private CompanyKnowledgeCommand group;

    @Parameters(index = "0", arity = "0..1", paramLabel = "<pattern>")
    private String pattern;

    @Option(names = "--scope", paramLabel = "<company|channel|person>")
    private String scope;

    @Option(names = "--channel", paramLabel = "<channel_id>")
    private String channelId;

    @Option(names = "--prefix", paramLabel = "<dir>")
    private String prefix;

    @Option(names = "--limit", paramLabel = "<n>")
    private Integer limit;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      putIfNonNull(args, "pattern", pattern);
      putIfNonNull(args, "scope", scope);
      putIfNonNull(args, "channel_id", channelId);
      putIfNonNull(args, "prefix", prefix);
      putIfNonNull(args, "limit", limit);
      return group.company.invoke("knowledge_glob", args);
    }
  }

  @Command(
      name = "grep",
      description = "Search exact text or regex across visible knowledge files.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Grep implements Callable<Integer> {
    @ParentCommand private CompanyKnowledgeCommand group;

    @Parameters(index = "0", paramLabel = "<pattern>")
    private String pattern;

    @Option(names = "--scope", paramLabel = "<company|channel|person>")
    private String scope;

    @Option(names = "--channel", paramLabel = "<channel_id>")
    private String channelId;

    @Option(names = "--glob", paramLabel = "<pattern>")
    private String glob;

    @Option(names = "--regex")
    private boolean regex;

    @Option(names = "--context", paramLabel = "<n>")
    private Integer context;

    @Option(names = "--limit", paramLabel = "<n>")
    private Integer limit;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("pattern", pattern);
      putIfNonNull(args, "scope", scope);
      putIfNonNull(args, "channel_id", channelId);
      putIfNonNull(args, "glob", glob);
      if (regex) {
        args.put("regex", true);
      }
      putIfNonNull(args, "context", context);
      putIfNonNull(args, "limit", limit);
      return group.company.invoke("knowledge_grep", args);
    }
  }

  @Command(
      name = "search",
      description = "Full-text keyword search across visible knowledge files.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Search implements Callable<Integer> {
    @ParentCommand private CompanyKnowledgeCommand group;

    @Parameters(index = "0", paramLabel = "<query>")
    private String query;

    @Option(names = "--scope", paramLabel = "<company|channel|person>")
    private String scope;

    @Option(names = "--channel", paramLabel = "<channel_id>")
    private String channelId;

    @Option(names = "--glob", paramLabel = "<pattern>")
    private String glob;

    @Option(names = "--limit", paramLabel = "<n>")
    private Integer limit;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("query", query);
      putIfNonNull(args, "scope", scope);
      putIfNonNull(args, "channel_id", channelId);
      putIfNonNull(args, "glob", glob);
      putIfNonNull(args, "limit", limit);
      return group.company.invoke("knowledge_search", args);
    }
  }

  @Command(
      name = "read",
      description = "Read a knowledge file by scope and path (with optional line slice).",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Read implements Callable<Integer> {
    @ParentCommand private CompanyKnowledgeCommand group;

    @Parameters(index = "0", paramLabel = "<path>")
    private String path;

    @Option(names = "--scope", required = true, paramLabel = "<company|channel|person>")
    private String scope;

    @Option(names = "--channel", paramLabel = "<channel_id>")
    private String channelId;

    @Option(names = "--start-line", paramLabel = "<n>")
    private Integer startLine;

    @Option(names = "--lines", paramLabel = "<n>")
    private Integer lineCount;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("scope", scope);
      args.put("path", path);
      putIfNonNull(args, "channel_id", channelId);
      putIfNonNull(args, "start_line", startLine);
      putIfNonNull(args, "line_count", lineCount);
      return group.company.invoke("knowledge_read", args);
    }
  }

  @Command(
      name = "write",
      description = "Create or replace a knowledge file using expected revision CAS.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Write implements Callable<Integer> {
    @ParentCommand private CompanyKnowledgeCommand group;

    @Parameters(index = "0", paramLabel = "<path>")
    private String path;

    @Option(names = "--scope", required = true, paramLabel = "<company|channel|person>")
    private String scope;

    @Option(names = "--channel", paramLabel = "<channel_id>")
    private String channelId;

    @Option(names = "--rev", required = true, paramLabel = "<expected_revision>")
    private int expectedRevision;

    @Option(names = "--content", paramLabel = "<text>")
    private String content;

    @Option(names = "--from-file", paramLabel = "<local_file>")
    private Path contentFile;

    @Option(names = "--summary", paramLabel = "<summary>")
    private String summary;

    @Override
    public Integer call() throws IOException {
      var text =
          contentFile != null ? Files.readString(contentFile, StandardCharsets.UTF_8) : content;
      var args = new LinkedHashMap<String, Object>();
      args.put("scope", scope);
      args.put("path", path);
      args.put("expected_revision", expectedRevision);
      putIfNonNull(args, "channel_id", channelId);
      putIfNonNull(args, "content", text);
      putIfNonNull(args, "summary", summary);
      return group.company.invoke("knowledge_write", args);
    }
  }

  @Command(
      name = "edit",
      description = "Surgically replace unique old_text with new_text under expected revision CAS.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Edit implements Callable<Integer> {
    @ParentCommand private CompanyKnowledgeCommand group;

    @Parameters(index = "0", paramLabel = "<path>")
    private String path;

    @Option(names = "--scope", required = true, paramLabel = "<company|channel|person>")
    private String scope;

    @Option(names = "--channel", paramLabel = "<channel_id>")
    private String channelId;

    @Option(names = "--rev", required = true, paramLabel = "<expected_revision>")
    private int expectedRevision;

    @Option(names = "--old", required = true, paramLabel = "<old_text>")
    private String oldText;

    @Option(names = "--new", required = true, paramLabel = "<new_text>")
    private String newText;

    @Option(names = "--summary", paramLabel = "<summary>")
    private String summary;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("scope", scope);
      args.put("path", path);
      args.put("expected_revision", expectedRevision);
      args.put("old_text", oldText);
      args.put("new_text", newText);
      putIfNonNull(args, "channel_id", channelId);
      putIfNonNull(args, "summary", summary);
      return group.company.invoke("knowledge_edit", args);
    }
  }

  @Command(
      name = "append",
      description = "Atomically append text or CSV/TSV rows to a knowledge file.",
      mixinStandardHelpOptions = true,
      exitCodeOnInvalidInput = CompanySocketClient.EXIT_ERROR,
      exitCodeOnExecutionException = CompanySocketClient.EXIT_ERROR)
  static final class Append implements Callable<Integer> {
    @ParentCommand private CompanyKnowledgeCommand group;

    @Parameters(index = "0", paramLabel = "<path>")
    private String path;

    @Option(names = "--scope", required = true, paramLabel = "<company|channel|person>")
    private String scope;

    @Option(names = "--channel", paramLabel = "<channel_id>")
    private String channelId;

    @Option(names = "--text", paramLabel = "<text>")
    private String text;

    @Option(names = "--rows-json", paramLabel = "<json>")
    private String rowsJson;

    @Option(names = "--id-column", paramLabel = "<col>")
    private String idColumn;

    @Option(names = "--create")
    private boolean createIfMissing;

    @Option(names = "--summary", paramLabel = "<summary>")
    private String summary;

    @Override
    public Integer call() {
      var args = new LinkedHashMap<String, Object>();
      args.put("scope", scope);
      args.put("path", path);
      putIfNonNull(args, "channel_id", channelId);
      putIfNonNull(args, "text", text);
      if (rowsJson != null && !rowsJson.isBlank()) {
        var trimmed = rowsJson.trim();
        if (!trimmed.startsWith("[") || !trimmed.endsWith("]")) {
          throw new IllegalArgumentException("--rows-json must be a JSON array of string arrays.");
        }
        args.put("rows", KnowledgeAppendOps.parseRows(YamlUtil.parseList(trimmed)));
      }
      putIfNonNull(args, "id_column", idColumn);
      if (createIfMissing) {
        args.put("create_if_missing", true);
      }
      putIfNonNull(args, "summary", summary);
      return group.company.invoke("knowledge_append", args);
    }
  }

  private static void putIfNonNull(Map<String, Object> args, String key, Object value) {
    if (value != null) {
      args.put(key, value);
    }
  }
}
