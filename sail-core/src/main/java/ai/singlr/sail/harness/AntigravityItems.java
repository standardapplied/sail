/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.stream.Collectors;

/**
 * What agy's calls say, as a chat's neutral items, apart from the exchange they arrive in ({@link
 * AntigravityWire}): a call's row, its end, the card for a call it asks to make and the answer that
 * card takes, and the protocol's lines.
 */
final class AntigravityItems {

  private final AntigravityChat chat;

  /** The items of {@code chat}, in whose words a call's kind and detail are. */
  AntigravityItems(AntigravityChat chat) {
    this.chat = chat;
  }

  ChatItem.Tool tool(Map<String, Object> call) {
    var name = String.valueOf(call.get("name"));
    var input = AntigravityChat.map(call.get("rawInput"));
    return new ChatItem.Tool(
        null,
        AntigravityChat.text(call, "toolCallId"),
        chat.kind(name),
        words(call, input),
        chat.detail(name, input),
        false);
  }

  /** A call's row: the words the model gave it ({@code toolSummary}), else agy's title for it. */
  private static String words(Map<String, Object> call, Map<String, Object> input) {
    var summary = AntigravityChat.text(input, "toolSummary");
    return summary != null && !summary.isBlank() ? summary : AntigravityChat.text(call, "title");
  }

  /** The end of {@code call}: what it gave back, its content's text, failed by its status. */
  static ChatItem.ToolDone done(Map<String, Object> call) {
    var output =
        AntigravityChat.maps(call.get("content")).stream()
            .map(part -> AntigravityChat.text(AntigravityChat.map(part.get("content")), "text"))
            .filter(Objects::nonNull)
            .collect(Collectors.joining("\n"));
    return new ChatItem.ToolDone(
        null,
        AntigravityChat.text(call, "toolCallId"),
        output.isEmpty() ? null : output,
        "failed".equals(call.get("status")),
        false);
  }

  /** The card for the request {@code id} to make {@code call}. */
  ChatItem.Permission permission(String id, Map<String, Object> call) {
    var name = String.valueOf(call.get("name"));
    var input = AntigravityChat.map(call.get("rawInput"));
    return new ChatItem.Permission(
        id,
        AntigravityChat.text(call, "toolCallId"),
        null,
        chat.kind(name),
        words(call, input),
        null,
        chat.detail(name, input),
        List.of(),
        false);
  }

  /**
   * The answer to the request {@code id} that asked {@code params}: the option of its {@code
   * options} whose kind the person's decision names. A denial's words reach no one: the protocol
   * has no place for them.
   *
   * @throws IllegalArgumentException for a decision agy offered no option of
   */
  String answer(Object id, Map<String, Object> params, ChatWire.Reply reply) {
    var call = AntigravityChat.map(params.get("toolCall"));
    var kind =
        switch (reply.decision()) {
          case ALLOW -> "allow_once";
          case DENY -> "reject_once";
          case ALLOW_ALWAYS ->
              throw new IllegalArgumentException(
                  chat.noAlways(
                      String.valueOf(call.get("name")),
                      AntigravityChat.map(call.get("rawInput")),
                      List.of()));
          case ANSWER ->
              throw new IllegalArgumentException("agy asked to make a call, not a question.");
        };
    var option =
        AntigravityChat.maps(params.get("options")).stream()
            .filter(offered -> kind.equals(offered.get("kind")))
            .map(offered -> offered.get("optionId"))
            .findFirst()
            .orElseThrow(() -> new IllegalArgumentException("agy did not offer to " + kind));
    return outcome(id, object("outcome", "selected", "optionId", option));
  }

  /** The answer {@code outcome} to agy's request {@code id}, by its own id. */
  static String outcome(Object id, Map<String, Object> outcome) {
    return YamlUtil.dumpJson(
        object("jsonrpc", "2.0", "id", id, "result", object("outcome", outcome)));
  }

  static String request(String id, String method, Map<String, Object> params) {
    return YamlUtil.dumpJson(
        object("jsonrpc", "2.0", "id", id, "method", method, "params", params));
  }

  static Map<String, Object> object(Object... pairs) {
    var object = new LinkedHashMap<String, Object>();
    for (var index = 0; index < pairs.length; index += 2) {
      object.put((String) pairs[index], pairs[index + 1]);
    }
    return object;
  }
}
