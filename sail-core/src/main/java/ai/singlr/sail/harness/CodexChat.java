/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatItem.Detail;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * Codex in a chat, as 0.163.0 was recorded: its app server ({@code codex app-server}), one process
 * for a chat's whole life, spoken with over its pipes ({@link CodexWire}); never {@code codex
 * exec}, which is a process a turn. It signs in as its terminal does: on the sign-in a person made
 * in their workspace, which the app server reads from Codex's own store with nothing asked of it,
 * or on a stored key, which the app server does not take from its environment alone (recorded: with
 * the variable set it still said the ChatGPT account), so it is handed by the provider the command
 * line declares ({@link Codex#providerOptions}), under an id drawn for this launch. None of the app
 * server's own sign-in requests is ever sent. Its one mode is the terminal's, full access, in which
 * it was recorded asking nothing.
 */
final class CodexChat implements HarnessChat {

  /**
   * The owner's one choice of how a Codex chat signs in: {@code true}, on the ChatGPT sign-in a
   * person made in their workspace or on a stored key; {@code false}, on a stored key only.
   */
  static final boolean TAKES_WORKSPACE_SIGN_IN = true;

  private final String name;
  private final List<Harness.Mode> modes;
  private final String variable;
  private final boolean inside;
  private final String provider = Codex.providerId();

  /**
   * The chat of the harness a person reads as {@code name}, in its terminal's {@code modes}, a
   * stored key handed in {@code variable}, taking the workspace's own sign-in only when {@code
   * inside}.
   */
  CodexChat(String name, List<Harness.Mode> modes, String variable, boolean inside) {
    this.name = name;
    this.modes = List.copyOf(modes);
    this.variable = variable;
    this.inside = inside;
  }

  /** The app server on its pipes, a stored key's provider declared when one is handed. */
  @Override
  public List<String> argv(Launch launch) {
    var command = new ArrayList<>(List.of("codex", "app-server"));
    if (launch.stored()) {
      Codex.providerOptions(provider, variable)
          .forEach(option -> command.addAll(List.of("-c", option)));
    }
    return List.copyOf(command);
  }

  @Override
  public Wire wire(Launch launch) {
    return new CodexWire(this, launch, launch.stored() ? provider : null);
  }

  @Override
  public List<Harness.Mode> modes() {
    return modes;
  }

  @Override
  public boolean asks() {
    return false;
  }

  /** As its launch was told ({@link #TAKES_WORKSPACE_SIGN_IN}). */
  @Override
  public boolean signsInInside() {
    return inside;
  }

  /**
   * Codex has no word of its own to sign in from inside a session (0.163's binary holds none; it
   * signs in as it starts, or by {@code codex login}), so the word a person tries opens its sign-in
   * instead of being sent to the model as words.
   */
  @Override
  public String signInWord() {
    return "/login";
  }

  /** What each of the app server's items does, by its type; one of any other type is no tool. */
  @Override
  public ChatItem.ToolKind kind(String tool) {
    return switch (tool) {
      case "commandExecution" -> ChatItem.ToolKind.COMMAND;
      case "fileChange" -> ChatItem.ToolKind.EDIT;
      case "mcpToolCall" -> ChatItem.ToolKind.MCP;
      case "webSearch" -> ChatItem.ToolKind.WEB;
      default -> ChatItem.ToolKind.OTHER;
    };
  }

  /**
   * An item's detail from its fields as the app server names them: {@code command}, whole, as Codex
   * ran it (recorded); every file of a {@code fileChange}'s {@code changes}, which may be several
   * (recorded: one added and one changed in one item); a search's {@code query} and an MCP tool's
   * {@code tool} with its {@code arguments} (both recorded).
   */
  @Override
  public Detail detail(String tool, Map<String, Object> input) {
    return switch (tool) {
      case "commandExecution" -> new Detail.Command(text(input, "command"), false, false);
      case "fileChange" ->
          new Detail.Edit(maps(input.get("changes")).stream().map(this::change).toList());
      case "webSearch" -> new Detail.Search(text(input, "query"), null, false);
      default ->
          new Detail.Other(
              text(input, "tool"), YamlUtil.dumpJsonValue(input.get("arguments")), false);
    };
  }

  /**
   * One file's change: an added or deleted file's {@code diff} is its content, a changed file's a
   * unified diff, read as the lines before and after; a changed file that moved names where to.
   */
  private ChatItem.Change change(Map<String, Object> change) {
    var kind = map(change.get("kind"));
    var path = text(change, "path");
    var diff = text(change, "diff");
    return switch (String.valueOf(kind.get("type"))) {
      case "add" ->
          new ChatItem.Change(ChatItem.ChangeKind.ADD, path, null, null, diff, false, false);
      case "delete" ->
          new ChatItem.Change(ChatItem.ChangeKind.DELETE, path, null, diff, null, false, false);
      default ->
          kind.get("move_path") instanceof String moved
              ? new ChatItem.Change(
                  ChatItem.ChangeKind.MOVE,
                  moved,
                  path,
                  side(diff, '-'),
                  side(diff, '+'),
                  false,
                  false)
              : new ChatItem.Change(
                  ChatItem.ChangeKind.CHANGE,
                  path,
                  null,
                  side(diff, '-'),
                  side(diff, '+'),
                  false,
                  false);
    };
  }

  /** The lines of a unified {@code diff} on the side {@code mark} marks, with those on both. */
  private static String side(String diff, char mark) {
    var lines = new StringBuilder();
    if (diff != null) {
      diff.lines()
          .filter(line -> !line.isEmpty() && (line.charAt(0) == mark || line.charAt(0) == ' '))
          .forEach(line -> lines.append(line, 1, line.length()).append('\n'));
    }
    return lines.toString();
  }

  /** None: in full access Codex asks nothing, so there is no call to allow always. */
  @Override
  public List<ChatItem.Always> always(
      String tool, Map<String, Object> input, List<Object> suggestions) {
    return List.of();
  }

  @Override
  public String noAlways(String tool, Map<String, Object> input, List<Object> suggestions) {
    return name + " asks nothing in a chat, so there is nothing to allow always.";
  }

  @SuppressWarnings("unchecked")
  static Map<String, Object> map(Object value) {
    return value instanceof Map<?, ?> map ? (Map<String, Object>) map : Map.of();
  }

  static List<Map<String, Object>> maps(Object value) {
    return value instanceof List<?> list ? list.stream().map(CodexChat::map).toList() : List.of();
  }

  static String text(Map<String, Object> from, String key) {
    return from.get(key) instanceof String text ? text : null;
  }

  static long count(Object value) {
    return value instanceof Number number ? number.longValue() : 0;
  }
}
