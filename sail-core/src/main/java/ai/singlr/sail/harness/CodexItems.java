/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.engine.ChatItem;
import java.time.Instant;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import java.util.stream.Stream;

/**
 * What Codex's app server's items and notices say, as a chat's neutral items, apart from the
 * exchange they arrive in ({@link CodexWire}): a tool's row and what it gave back, the models a
 * sign-in may use, a retry, and what a failed turn says of the sign-in.
 */
final class CodexItems {

  private static final String SEARCH = "webSearch";

  /** The count the app server's retry notice ends in: this try of how many. */
  private static final Pattern RETRY = Pattern.compile("(\\d{1,3})/(\\d{1,3})\\s*$");

  private static final DateTimeFormatter RESETS =
      DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm 'UTC'").withZone(ZoneOffset.UTC);

  private final HarnessChat chat;

  /** The items of {@code chat}, in whose words a tool's kind and detail are. */
  CodexItems(HarnessChat chat) {
    this.chat = chat;
  }

  /** Whether an item of {@code type} is a tool a person is shown a row for. */
  boolean isTool(String type) {
    return chat.kind(type) != ChatItem.ToolKind.OTHER;
  }

  ChatItem.Tool tool(String type, Map<String, Object> item) {
    return new ChatItem.Tool(
        null,
        CodexChat.text(item, "id"),
        chat.kind(type),
        words(type, item),
        chat.detail(type, item),
        false);
  }

  /** The end of the tool {@code item}: what it gave back, failed by its status, error or exit. */
  static ChatItem.ToolDone done(String type, Map<String, Object> item) {
    var failed =
        item.containsKey("status") && !"completed".equals(item.get("status"))
            || item.get("error") != null
            || item.get("exitCode") instanceof Number code && code.intValue() != 0;
    return new ChatItem.ToolDone(
        null, CodexChat.text(item, "id"), output(type, item), failed, false);
  }

  /**
   * The retry {@code error} says, the {@code heard}th of its turn: in the app server's own count
   * where its words end in one (recorded: "Reconnecting... 2/5"), else as counted here.
   */
  ChatItem.Retrying retrying(Map<String, Object> error, int heard) {
    var counted = RETRY.matcher(String.valueOf(error.get("message")));
    var said = counted.find();
    return new ChatItem.Retrying(
        said ? Integer.parseInt(counted.group(1)) : heard,
        said ? Integer.parseInt(counted.group(2)) : heard,
        0,
        CodexChat.text(error, "additionalDetails"),
        false);
  }

  /**
   * A tool's row: a command as Codex read it out of its shell wrapper ({@code commandActions}, when
   * it read exactly one), the files a change touches, a search's query, an MCP server's tool.
   */
  private static String words(String type, Map<String, Object> item) {
    return switch (type) {
      case "commandExecution" -> {
        var actions = CodexChat.maps(item.get("commandActions"));
        yield actions.size() == 1 && actions.getFirst().get("command") instanceof String read
            ? read
            : CodexChat.text(item, "command");
      }
      case "fileChange" ->
          String.join(
              ", ",
              CodexChat.maps(item.get("changes")).stream()
                  .map(c -> String.valueOf(c.get("path")))
                  .toList());
      case "webSearch" -> CodexChat.text(item, "query");
      default -> item.get("server") + " " + item.get("tool");
    };
  }

  /**
   * What a tool gave back: a command's output; an MCP tool's text ({@code result.content}); a
   * search's results, each its title and its address (all three recorded); a file change's nothing.
   */
  private static String output(String type, Map<String, Object> item) {
    return switch (type) {
      case "mcpToolCall" -> lines(CodexChat.map(item.get("result")).get("content"), "text", null);
      case SEARCH -> lines(item.get("results"), "title", "url");
      default -> CodexChat.text(item, "aggregatedOutput");
    };
  }

  /** Each of {@code entries}' {@code first} and {@code second} that it has, an entry a line. */
  private static String lines(Object entries, String first, String second) {
    var lines =
        CodexChat.maps(entries).stream()
            .map(
                entry ->
                    Stream.of(CodexChat.text(entry, first), CodexChat.text(entry, second))
                        .filter(Objects::nonNull)
                        .collect(Collectors.joining(" ")))
            .filter(line -> !line.isEmpty())
            .collect(Collectors.joining("\n"));
    return lines.isEmpty() ? null : lines;
  }

  /**
   * What a failed turn says of the sign-in: a key or sign-in the provider refused ({@code
   * unauthorized}, or an HTTP 401 under any of its connection errors, recorded for a false key), or
   * a limit reached ({@code usageLimitExceeded}, as its schema names it), which resets when the app
   * server last said its limit does.
   */
  static LoginOutcome login(Object info, long limitResets) {
    if ("usageLimitExceeded".equals(info)) {
      return new LoginOutcome.Limited(
          limitResets > 0 ? RESETS.format(Instant.ofEpochSecond(limitResets)) : null);
    }
    var refused =
        "unauthorized".equals(info)
            || CodexChat.map(info).values().stream()
                .anyMatch(
                    error -> CodexChat.count(CodexChat.map(error).get("httpStatusCode")) == 401);
    return refused ? new LoginOutcome.Refused() : null;
  }

  static List<ChatItem.Model> models(Map<String, Object> result) {
    return CodexChat.maps(result.get("data")).stream()
        .filter(listed -> !Boolean.TRUE.equals(listed.get("hidden")))
        .filter(listed -> HarnessChat.Launch.isModel(CodexChat.text(listed, "id")))
        .map(
            listed ->
                new ChatItem.Model(
                    CodexChat.text(listed, "id"),
                    CodexChat.text(listed, "displayName"),
                    CodexChat.text(listed, "description"),
                    null,
                    false))
        .toList();
  }
}
