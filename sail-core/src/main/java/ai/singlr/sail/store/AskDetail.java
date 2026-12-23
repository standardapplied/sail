/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatWire;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** JSON detail codecs for {@code ask} and {@code answer} messages in {@link AskStore}. */
final class AskDetail {

  record Parsed(String to, String requestId, boolean answered, String withdrawn) {}

  private AskDetail() {}

  /**
   * Whether the message row {@code m} names is an ask neither answered nor withdrawn: the one
   * reading of an ask's state in SQL, over the keys {@link #withAnswered} and {@link
   * #withWithdrawn} write.
   */
  static String open(String m) {
    return ("%1$s.kind = 'ask'"
            + " AND json_extract(%1$s.detail, '$.ask.answered') IS NULL"
            + " AND json_extract(%1$s.detail, '$.ask.withdrawn') IS NULL")
        .formatted(m);
  }

  static String askJson(
      String to,
      String requestId,
      String question,
      List<String> options,
      Map<String, Object> requestFields,
      Map<String, Object> approval) {
    var ask = new LinkedHashMap<String, Object>();
    ask.put("to", to);
    ask.put("request_id", requestId);
    ask.put("question", question);
    ask.put("options", List.copyOf(options));
    ask.put("request", requestFields);
    if (approval != null && !approval.isEmpty()) {
      ask.put("approval", approval);
    }
    return YamlUtil.dumpJson(Map.of("ask", ask));
  }

  static String answerJson(MessageId askId, ChatWire.Reply reply) {
    var answer = new LinkedHashMap<String, Object>();
    answer.put("ask", askId.format());
    answer.putAll(ChatWire.replyFields(reply));
    return YamlUtil.dumpJson(Map.of("answer", answer));
  }

  static String withWithdrawn(String detailJson, String words) {
    var detail = parseDetail(detailJson);
    askMap(detail).put("withdrawn", words);
    return YamlUtil.dumpJson(detail);
  }

  static String withAnswered(
      String detailJson, String by, ChatWire.Reply reply, MessageId answerId) {
    var detail = parseDetail(detailJson);
    var answered = new LinkedHashMap<String, Object>();
    answered.put("by", by);
    answered.putAll(ChatWire.replyFields(reply));
    answered.put("answer", answerId.format());
    askMap(detail).put("answered", answered);
    return YamlUtil.dumpJson(detail);
  }

  static Parsed parseAsk(String detailJson) {
    var ask = askMap(parseDetail(detailJson));
    var to = (String) ask.get("to");
    var requestId = (String) ask.get("request_id");
    var answered = ask.get("answered") != null;
    var withdrawn = ask.get("withdrawn") instanceof String s ? s : null;
    return new Parsed(to, requestId, answered, withdrawn);
  }

  /**
   * Builds a concise single-line summary for {@code thread.ask.summary} (N2): for an approval, its
   * action and target name; otherwise the ask's question clipped to {@link
   * MessagingLimits#ASK_SUMMARY_MAX}. Returns {@code null} when blank or unparseable.
   */
  @SuppressWarnings("unchecked")
  static String summarizeAsk(String detailJson) {
    if (detailJson == null || detailJson.isBlank()) {
      return null;
    }
    Map<String, Object> detail;
    try {
      detail = YamlUtil.parseJsonLine(detailJson, MessagingLimits.DETAIL_MAX);
    } catch (RuntimeException invalid) {
      return null;
    }
    if (!(detail.get("ask") instanceof Map<?, ?> rawAsk)) {
      return null;
    }
    var ask = (Map<String, Object>) rawAsk;
    var question = stringField(ask, "question");
    if (ask.get("approval") instanceof Map<?, ?> rawApproval) {
      var approvalSummary = summarizeApproval((Map<String, Object>) rawApproval, ask, question);
      if (approvalSummary != null) {
        return MessagingLimits.clipOneLine(approvalSummary, MessagingLimits.ASK_SUMMARY_MAX);
      }
    }
    return MessagingLimits.clipOneLine(question, MessagingLimits.ASK_SUMMARY_MAX);
  }

  private static String summarizeApproval(
      Map<String, Object> approval, Map<String, Object> ask, String question) {
    var action = stringField(approval, "action");
    if (action == null) {
      return question;
    }
    var channelName = stringField(approval, "target_channel_name");
    var threadTitle = stringField(approval, "target_thread_title");
    return switch (action) {
      case "post_message" ->
          targetSuffix("Post to", channelName != null ? "#" + channelName : threadTitle);
      case "spawn_thread" ->
          targetSuffix(
              "Start sub-thread in", channelName != null ? "#" + channelName : threadTitle);
      case "spawn_plan" ->
          approval.get("spawn_plan") instanceof List<?> list && !list.isEmpty()
              ? "Run " + list.size() + "-step delegation plan"
              : "Run delegation plan";
      case "task_set" -> targetSuffix("Update task", threadTitle);
      case "connector_call" -> summarizeConnectorCall(approval);
      case "artifact_publish" -> {
        var name = stringField(approval, "title");
        if (name == null) {
          name = stringField(approval, "file_path");
        }
        yield targetSuffix("Publish", name);
      }
      case "mcp_tool" -> {
        if (question != null) {
          yield question;
        }
        var toolName = nestedString(ask, "request", "detail", "name");
        yield targetSuffix("Run", toolName);
      }
      default -> question != null ? question : action;
    };
  }

  private static String summarizeConnectorCall(Map<String, Object> approval) {
    var tool = stringField(approval, "tool");
    var connector = stringField(approval, "connector_name");
    if (connector == null) {
      connector = stringField(approval, "connector_slug");
    }
    if (tool != null && connector != null) {
      return tool + " on " + connector;
    }
    if (tool != null) {
      return tool;
    }
    return connector != null ? "Call " + connector : "Call connector";
  }

  private static String targetSuffix(String verb, String target) {
    return target == null ? verb : verb + " " + target;
  }

  private static String stringField(Map<String, Object> map, String key) {
    return map.get(key) instanceof String s && !s.isBlank() ? s.strip() : null;
  }

  @SuppressWarnings("unchecked")
  private static String nestedString(Map<String, Object> map, String... path) {
    Object cur = map;
    for (var key : path) {
      if (!(cur instanceof Map<?, ?> next)) {
        return null;
      }
      cur = ((Map<String, Object>) next).get(key);
    }
    return cur instanceof String s && !s.isBlank() ? s.strip() : null;
  }

  static ThreadMessages.Message withDetail(ThreadMessages.Message message, String detail) {
    return new ThreadMessages.Message(
        message.id(),
        message.clientId(),
        message.threadId(),
        message.seq(),
        message.authorId(),
        message.at(),
        message.kind(),
        message.text(),
        message.mentions(),
        message.replyWhen(),
        message.turn(),
        message.steps(),
        message.seconds(),
        detail,
        message.event(),
        message.directed(),
        message.refs());
  }

  private static Map<String, Object> parseDetail(String detailJson) {
    return new LinkedHashMap<>(YamlUtil.parseJsonLine(detailJson, MessagingLimits.DETAIL_MAX));
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> askMap(Map<String, Object> detail) {
    var raw = detail.get("ask");
    if (!(raw instanceof Map<?, ?> map)) {
      throw new IllegalStateException("Ask message detail is missing its ask object.");
    }
    var copy = new LinkedHashMap<>((Map<String, Object>) map);
    detail.put("ask", copy);
    return copy;
  }
}
