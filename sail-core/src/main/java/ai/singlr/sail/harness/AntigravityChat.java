/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatItem.Detail;
import java.util.List;
import java.util.Map;

/**
 * Antigravity in a chat, as 1.5.24 was recorded: {@code agy acp}, one process for a chat's whole
 * life, spoken with in the Agent Client Protocol over its pipes ({@link AntigravityWire}). Its
 * headless stream ({@code agy -p}) cannot answer what it asks (1.5.24, measured: an answer ends the
 * session), so it is never used. Sail offers it no file system and no terminal of its own: agy
 * reads, writes and runs in the workspace itself. It signs in as its terminal does, on the Google
 * sign-in a person made in their workspace, or on a stored key it is told to take ({@code
 * authenticate}); Google's terms permit wrapping the unmodified harness in another interface over
 * this protocol (2026-12-01).
 */
final class AntigravityChat implements HarnessChat {

  /**
   * The owner's one choice of how an Antigravity chat signs in: {@code true}, on the Google sign-in
   * a person made in their workspace or on a stored key; {@code false}, on a stored key only.
   */
  static final boolean TAKES_WORKSPACE_SIGN_IN = true;

  private final String name;
  private final boolean inside;

  /** The chat of the harness a person reads as {@code name}, its workspace sign-in taken if so. */
  AntigravityChat(String name, boolean inside) {
    this.name = name;
    this.inside = inside;
  }

  /** {@code agy acp}, given its flag that asks nothing where the launch is in that mode. */
  @Override
  public List<String> argv(Launch launch) {
    return skipsPermissions(launch.mode())
        ? List.of("agy", "acp", Antigravity.SKIPS_PERMISSIONS.args().strip())
        : List.of("agy", "acp");
  }

  @Override
  public Wire wire(Launch launch) {
    return new AntigravityWire(this, launch);
  }

  /**
   * The modes {@code session/new} lists in a workspace, by agy's own names (1.5.24, measured), then
   * its flag that asks nothing, which it lists as none: launched with it, {@code session/new} still
   * lists those three and says {@code default}, and an edit it made asked nothing (1.5.25,
   * measured).
   */
  @Override
  public List<Harness.Mode> modes() {
    return List.of(
        new Harness.Mode("default", "Asks first", "Asks before edits and commands.", "", false),
        new Harness.Mode(
            "accept-edits",
            "Edits freely",
            "Edits files without asking; asks before commands.",
            "",
            false),
        new Harness.Mode("plan", "Plans first", "Plans carefully before it acts.", "", false),
        Antigravity.SKIPS_PERMISSIONS);
  }

  /** Whether {@code mode} is agy's flag that asks nothing, which only a launch sets. */
  static boolean skipsPermissions(String mode) {
    return Antigravity.SKIPS_PERMISSIONS.name().equals(mode);
  }

  @Override
  public boolean asks() {
    return true;
  }

  /** As its launch was told ({@link #TAKES_WORKSPACE_SIGN_IN}). */
  @Override
  public boolean signsInInside() {
    return inside;
  }

  /**
   * agy has no word that signs in from inside a session; it signs in as it starts, or by {@code agy
   * acp --login}, so the word a person tries opens its sign-in instead of reaching the model.
   */
  @Override
  public String signInWord() {
    return "/login";
  }

  /** What each of agy's recorded tools does, by its own name; any other is no kind of Sail's. */
  @Override
  public ChatItem.ToolKind kind(String tool) {
    return switch (tool) {
      case "run_command" -> ChatItem.ToolKind.COMMAND;
      case "write_file", "edit_file" -> ChatItem.ToolKind.EDIT;
      default -> ChatItem.ToolKind.OTHER;
    };
  }

  /**
   * A call's detail from its input as agy names it (1.5.24, recorded): {@code CommandLine}
   * (run_command), {@code Path} and {@code Content} (write_file, the whole file), {@code Path},
   * {@code Target} and {@code Replacement} (edit_file); any other is its input as JSON.
   */
  @Override
  public Detail detail(String tool, Map<String, Object> input) {
    return switch (tool) {
      case "run_command" -> new Detail.Command(text(input, "CommandLine"), false, false);
      case "write_file" ->
          new Detail.Edit(
              List.of(
                  new ChatItem.Change(
                      ChatItem.ChangeKind.CHANGE,
                      text(input, "Path"),
                      null,
                      null,
                      text(input, "Content"),
                      false,
                      false)));
      case "edit_file" ->
          new Detail.Edit(
              List.of(
                  new ChatItem.Change(
                      ChatItem.ChangeKind.CHANGE,
                      text(input, "Path"),
                      null,
                      text(input, "Target"),
                      text(input, "Replacement"),
                      false,
                      false)));
      default -> new Detail.Other(tool, YamlUtil.dumpJsonValue(input), false);
    };
  }

  /** None: agy offers to allow a call once or to deny it, never always (1.5.24, recorded). */
  @Override
  public List<ChatItem.Always> always(
      String tool, Map<String, Object> input, List<Object> suggestions) {
    return List.of();
  }

  @Override
  public String noAlways(String tool, Map<String, Object> input, List<Object> suggestions) {
    return name + " offers to allow a call once, never always.";
  }

  @SuppressWarnings("unchecked")
  static Map<String, Object> map(Object value) {
    return value instanceof Map<?, ?> map ? (Map<String, Object>) map : Map.of();
  }

  static List<Map<String, Object>> maps(Object value) {
    return value instanceof List<?> list
        ? list.stream().map(AntigravityChat::map).toList()
        : List.of();
  }

  static String text(Map<String, Object> from, String key) {
    return from.get(key) instanceof String text ? text : null;
  }

  static long count(Object value) {
    return value instanceof Number number ? number.longValue() : 0;
  }
}
