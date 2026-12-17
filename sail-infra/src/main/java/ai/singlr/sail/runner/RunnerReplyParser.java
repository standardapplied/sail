/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ChatWire;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * Parses {@code reply} payloads arriving over {@code turn.answer} / {@code chat.answer} RPCs into a
 * validated {@link ChatWire.Reply}. Structured JSON maps (produced by {@link
 * ChatWire#replyFields(ChatWire.Reply)}) support all decisions including {@link
 * ChatWire.Decision#ANSWER}; plain decision strings are accepted only for parameterless decisions.
 */
final class RunnerReplyParser {

  private RunnerReplyParser() {}

  static ChatWire.Reply parse(Object raw) {
    if (raw instanceof ChatWire.Reply reply) {
      return reply;
    }
    if (raw instanceof Map<?, ?> map) {
      return parseMap(map);
    }
    if (raw instanceof String text) {
      return parseString(text.strip());
    }
    throw new IllegalArgumentException("A chat reply is required.");
  }

  private static ChatWire.Reply parseMap(Map<?, ?> map) {
    var decisionWire = map.get("decision") instanceof String value ? value.strip() : "";
    var decision = ChatWire.Decision.named(decisionWire.toLowerCase(Locale.ROOT));
    var message = map.get("message") instanceof String value ? value : null;
    var answers = parseAnswers(map.get("answers"));
    return new ChatWire.Reply(decision, message, answers);
  }

  private static List<ChatWire.Answer> parseAnswers(Object raw) {
    if (raw == null) {
      return List.of();
    }
    if (!(raw instanceof List<?> list)) {
      throw new IllegalArgumentException("answers must be a list.");
    }
    var result = new ArrayList<ChatWire.Answer>(list.size());
    for (var entry : list) {
      if (!(entry instanceof Map<?, ?> item)) {
        throw new IllegalArgumentException("Each answer must be an object.");
      }
      var question = item.get("question") instanceof String value ? value : null;
      var chosen = new ArrayList<String>();
      if (item.get("chosen") instanceof List<?> rawChosen) {
        for (var choice : rawChosen) {
          if (!(choice instanceof String label)) {
            throw new IllegalArgumentException("Each chosen option must be a string.");
          }
          chosen.add(label);
        }
      } else if (item.get("chosen") != null) {
        throw new IllegalArgumentException("chosen must be a list of strings.");
      }
      String own = null;
      if (item.get("own") instanceof String value) {
        own = value;
      } else if (item.get("other") instanceof String value) {
        own = value;
      }
      result.add(new ChatWire.Answer(question, chosen, own));
    }
    return result;
  }

  private static ChatWire.Reply parseString(String text) {
    if (Strings.isBlank(text)) {
      throw new IllegalArgumentException("A chat reply is required.");
    }
    var decision = ChatWire.Decision.named(text.toLowerCase(Locale.ROOT));
    if (decision == ChatWire.Decision.ANSWER) {
      throw new IllegalArgumentException(
          "An 'answer' reply must be passed as a structured object containing answers.");
    }
    return new ChatWire.Reply(decision, null, List.of());
  }
}
