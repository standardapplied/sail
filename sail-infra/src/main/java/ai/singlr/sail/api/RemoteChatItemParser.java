/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * Pure, reflection-free parser translating {@code turn.event} wire item maps produced by remote
 * runner workers ({@code RunnerChatLog}) back into {@link ChatItem} and {@link ChatWire} records
 * for control-plane {@link ChatLog} ingestion.
 */
final class RemoteChatItemParser {

  private RemoteChatItemParser() {}

  static Record parse(Map<String, Object> item) {
    if (item == null) {
      return null;
    }
    var type = str(item, ChatWire.TYPE);
    if (type == null) {
      return null;
    }
    return switch (type) {
      case "message" ->
          new ChatWire.Message(
              nonNull(str(item, "text")),
              bool(item, "queued"),
              str(item, "client_id"),
              stringListOrNull(item.get("attachments")));
      case "text" ->
          new ChatItem.Text(
              str(item, "under"),
              nonNull(str(item, "text")),
              bool(item, "new_paragraph"),
              bool(item, "clipped"));
      case "tool" ->
          new ChatItem.Tool(
              str(item, "under"),
              nonNull(str(item, "id")),
              parseToolKind(str(item, "kind")),
              nonNull(str(item, "words")),
              parseDetail(item.get("detail")),
              bool(item, "clipped"));
      case "tool_done" ->
          new ChatItem.ToolDone(
              str(item, "under"),
              nonNull(str(item, "id")),
              str(item, "output"),
              bool(item, "failed"),
              bool(item, "clipped"));
      case "permission" ->
          new ChatItem.Permission(
              nonNull(str(item, "id")),
              str(item, "call"),
              str(item, "agent"),
              parseToolKind(str(item, "kind")),
              nonNull(str(item, "words")),
              str(item, "reason"),
              parseDetail(item.get("detail")),
              parseAlways(item.get("always")),
              bool(item, "clipped"));
      case "question" ->
          new ChatItem.Question(
              nonNull(str(item, "id")), str(item, "call"), parseAsked(item.get("questions")));
      case "plan" ->
          new ChatItem.Plan(
              nonNull(str(item, "id")),
              str(item, "call"),
              nonNull(str(item, "plan")),
              bool(item, "clipped"));
      case "withdrawn" -> new ChatItem.Withdrawn(nonNull(str(item, "id")));
      case "answered" ->
          new ChatWire.Answered(
              nonNull(str(item, "request")),
              parseDecision(str(item, "decision")),
              str(item, "message"),
              parseAnswers(item.get("answers")),
              str(item, "edited_text"));
      case "turn_ended" ->
          new ChatItem.TurnEnded(
              nullableDouble(item.get("cost_usd")),
              longVal(item.get("tokens_in")),
              longVal(item.get("tokens_out")),
              longVal(item.get("duration_ms")));
      case "failed" ->
          new ChatItem.Failed(nonNull(str(item, "words")), null, bool(item, "clipped"));
      case "interrupted" -> new ChatItem.Interrupted();
      case "signed_out" -> new ChatItem.SignedOut();
      case "told" -> new ChatWire.Told(nonNull(str(item, "text")));
      case "model_changed" -> new ChatItem.ModelChanged(nonNull(str(item, "model")));
      case "mode_changed" ->
          new ChatItem.ModeChanged(nonNull(str(item, "mode")), bool(item, "clipped"));
      default -> null;
    };
  }

  private static ChatItem.ToolKind parseToolKind(String raw) {
    if (raw != null) {
      for (var kind : ChatItem.ToolKind.values()) {
        if (kind.name().equalsIgnoreCase(raw)) {
          return kind;
        }
      }
    }
    return ChatItem.ToolKind.OTHER;
  }

  private static ChatItem.ChangeKind parseChangeKind(String raw) {
    if (raw != null) {
      for (var kind : ChatItem.ChangeKind.values()) {
        if (kind.name().equalsIgnoreCase(raw)) {
          return kind;
        }
      }
    }
    return ChatItem.ChangeKind.CHANGE;
  }

  @SuppressWarnings("unchecked")
  private static ChatItem.Detail parseDetail(Object raw) {
    if (!(raw instanceof Map<?, ?> rawMap)) {
      return null;
    }
    var map = (Map<String, Object>) rawMap;
    var type = str(map, ChatWire.TYPE);
    if (type == null) {
      return null;
    }
    return switch (type) {
      case "command" ->
          new ChatItem.Detail.Command(
              nonNull(str(map, "line")), bool(map, "background"), bool(map, "clipped"));
      case "edit" -> new ChatItem.Detail.Edit(parseChanges(map.get("changes")));
      case "read" -> new ChatItem.Detail.Read(nonNull(str(map, "path")), bool(map, "clipped"));
      case "search" ->
          new ChatItem.Detail.Search(
              nonNull(str(map, "what")), str(map, "where"), bool(map, "clipped"));
      case "fetch" -> new ChatItem.Detail.Fetch(nonNull(str(map, "address")), bool(map, "clipped"));
      case "other" ->
          new ChatItem.Detail.Other(
              nonNull(str(map, "name")), str(map, "input"), bool(map, "clipped"));
      default -> null;
    };
  }

  @SuppressWarnings("unchecked")
  private static List<ChatItem.Change> parseChanges(Object raw) {
    if (!(raw instanceof List<?> list)) {
      return List.of();
    }
    var out = new ArrayList<ChatItem.Change>(list.size());
    for (var elem : list) {
      if (!(elem instanceof Map<?, ?> rawMap)) {
        continue;
      }
      var map = (Map<String, Object>) rawMap;
      out.add(
          new ChatItem.Change(
              parseChangeKind(str(map, "kind")),
              nonNull(str(map, "path")),
              str(map, "from"),
              str(map, "before"),
              str(map, "after"),
              bool(map, "everywhere"),
              bool(map, "clipped")));
    }
    return out;
  }

  @SuppressWarnings("unchecked")
  private static List<ChatItem.Always> parseAlways(Object raw) {
    if (!(raw instanceof List<?> list)) {
      return List.of();
    }
    var out = new ArrayList<ChatItem.Always>(list.size());
    for (var elem : list) {
      if (elem instanceof Map<?, ?> rawMap) {
        var words = stringListOrNull(((Map<String, Object>) rawMap).get("words"));
        if (words != null) {
          out.add(new ChatItem.Always(words));
        }
      }
    }
    return out;
  }

  @SuppressWarnings("unchecked")
  private static List<ChatItem.Asked> parseAsked(Object raw) {
    if (!(raw instanceof List<?> list)) {
      return List.of();
    }
    var out = new ArrayList<ChatItem.Asked>(list.size());
    for (var elem : list) {
      if (!(elem instanceof Map<?, ?> rawMap)) {
        continue;
      }
      var map = (Map<String, Object>) rawMap;
      var choices = new ArrayList<ChatItem.Choice>();
      if (map.get("choices") instanceof List<?> rawChoices) {
        for (var c : rawChoices) {
          if (c instanceof Map<?, ?> cmap) {
            var cm = (Map<String, Object>) cmap;
            choices.add(
                new ChatItem.Choice(
                    nonNull(str(cm, "label")), str(cm, "about"), bool(cm, "clipped")));
          }
        }
      }
      out.add(
          new ChatItem.Asked(
              nonNull(str(map, "question")),
              str(map, "header"),
              choices,
              bool(map, "multi_select"),
              bool(map, "clipped")));
    }
    return out;
  }

  @SuppressWarnings("unchecked")
  private static List<ChatWire.Answer> parseAnswers(Object raw) {
    if (!(raw instanceof List<?> list)) {
      return List.of();
    }
    var out = new ArrayList<ChatWire.Answer>(list.size());
    for (var elem : list) {
      if (!(elem instanceof Map<?, ?> rawMap)) {
        continue;
      }
      var map = (Map<String, Object>) rawMap;
      var chosen = stringListOrNull(map.get("chosen"));
      out.add(
          new ChatWire.Answer(
              nonNull(str(map, "question")), chosen == null ? List.of() : chosen, str(map, "own")));
    }
    return out;
  }

  private static ChatWire.Decision parseDecision(String raw) {
    if (raw == null) {
      return ChatWire.Decision.ALLOW;
    }
    try {
      return ChatWire.Decision.named(raw);
    } catch (IllegalArgumentException bad) {
      return ChatWire.Decision.DENY;
    }
  }

  private static String str(Map<String, Object> map, String key) {
    return map.get(key) instanceof String s ? s : null;
  }

  private static String nonNull(String value) {
    return value == null ? "" : value;
  }

  private static boolean bool(Map<String, Object> map, String key) {
    return Boolean.TRUE.equals(map.get(key));
  }

  private static List<String> stringListOrNull(Object raw) {
    if (!(raw instanceof List<?> list)) {
      return null;
    }
    var out = new ArrayList<String>(list.size());
    for (var item : list) {
      if (item instanceof String s) {
        out.add(s);
      }
    }
    return out;
  }

  private static long longVal(Object raw) {
    return raw instanceof Number n ? n.longValue() : 0L;
  }

  private static Double nullableDouble(Object raw) {
    return raw instanceof Number n ? n.doubleValue() : null;
  }
}
