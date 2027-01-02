/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.store.InboxItem;
import ai.singlr.sail.store.MessageRefs;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Strict request-body and query parsers for {@link MessagingRouter}. */
final class MessagingRequest {

  private static final Set<String> CREATE_CHANNEL_FIELDS =
      Set.of("client_id", "name", "default_agent");
  private static final Set<String> UPDATE_CHANNEL_FIELDS =
      Set.of("name", "default_agent", "agents_paused");
  private static final Set<String> UPDATE_SERVER_FIELDS =
      Set.of("name", "cloak_default", "rl_opt_in", "daily_budget_cents", "agents_paused");
  private static final Set<String> ID_FIELDS = Set.of("id");
  private static final Set<String> CREATE_THREAD_FIELDS =
      Set.of(
          "client_id",
          "title",
          "text",
          "visibility",
          "mentions",
          "refs",
          "agent",
          "runner_id",
          "cross_channel_scope",
          "keep_alive",
          "template");
  private static final Set<String> READ_CHANNEL_FIELDS = Set.of("up_to");
  private static final Set<String> READ_THREAD_FIELDS = Set.of("seq");
  private static final Set<String> POST_MESSAGE_FIELDS =
      Set.of("client_id", "text", "when", "mentions", "refs");
  private static final Set<String> DIRECT_FIELDS = Set.of("direct");
  private static final Set<String> ANSWER_ASK_FIELDS =
      Set.of("client_id", "decision", "message", "answers", "edited_text");
  private static final Set<String> STEPS_QUERY = Set.of("after");
  private static final Set<String> TERMINAL_TICKET_FIELDS = Set.of("session", "open");
  private static final Set<String> RENAME_SESSION_FIELDS = Set.of("title");
  private static final Set<String> SNOOZE_FIELDS = Set.of("until");
  private static final Set<String> COMPUTER_DELETE_FIELDS = Set.of("confirm");
  private static final String NEXT_REPLY = "next_reply";
  private static final String INVALID_WHEN = "when must be \"now\" or \"after_this_step\".";
  private static final String INVALID_DIRECT = "direct must be \"owner\" or \"participants\".";

  record CreateChannel(String clientId, String name, String defaultAgent) {}

  record UpdateChannel(
      String name, boolean hasDefaultAgent, String defaultAgent, Boolean agentsPaused) {}

  record UpdateServer(
      boolean hasName,
      String name,
      Boolean cloakDefault,
      Boolean rlOptIn,
      Long dailyBudgetCents,
      Boolean agentsPaused) {}

  record MemberId(String id) {}

  record CreateThread(
      String clientId,
      String title,
      String text,
      ThreadStore.Visibility visibility,
      List<String> mentions,
      List<MessageRefs.Ref> refs,
      String agent,
      String runnerId,
      boolean crossChannelScope,
      boolean keepAlive,
      String template) {}

  record ReadChannel(Long upTo) {}

  record ReadThread(long seq) {}

  /** A thread's terminal ticket: to the session the client holds, a new one, or the server's. */
  record TerminalTicket(String session, boolean open) {}

  record PostMessage(
      String clientId,
      String text,
      ThreadMessages.ReplyWhen when,
      List<String> mentions,
      List<MessageRefs.Ref> refs) {}

  record AnswerAsk(String clientId, ChatWire.Reply reply) {}

  private MessagingRequest() {}

  static CreateChannel createChannel(Map<String, Object> body) {
    rejectUnknown(body, CREATE_CHANNEL_FIELDS);
    return new CreateChannel(
        requireString(body, "client_id"),
        requireString(body, "name"),
        optionalString(body, "default_agent"));
  }

  static UpdateChannel updateChannel(Map<String, Object> body) {
    rejectUnknown(body, UPDATE_CHANNEL_FIELDS);
    var hasName = body.containsKey("name");
    var hasAgent = body.containsKey("default_agent");
    var hasPaused = body.containsKey("agents_paused");
    if (!hasName && !hasAgent && !hasPaused) {
      throw new IllegalArgumentException("name, default_agent or agents_paused is required.");
    }
    var name = hasName ? requireString(body, "name") : null;
    var pausedRaw = body.get("agents_paused");
    if (hasPaused && !(pausedRaw instanceof Boolean)) {
      throw new IllegalArgumentException("agents_paused must be true or false.");
    }
    return new UpdateChannel(
        name, hasAgent, optionalString(body, "default_agent"), (Boolean) pausedRaw);
  }

  static UpdateServer updateServer(Map<String, Object> body) {
    rejectUnknown(body, UPDATE_SERVER_FIELDS);
    var hasName = body.containsKey("name");
    var hasCloak = body.containsKey("cloak_default");
    var hasRl = body.containsKey("rl_opt_in");
    var hasDaily = body.containsKey("daily_budget_cents");
    var hasPaused = body.containsKey("agents_paused");
    if (!hasName && !hasCloak && !hasRl && !hasDaily && !hasPaused) {
      throw new IllegalArgumentException(
          "name, cloak_default, rl_opt_in, daily_budget_cents or agents_paused is required.");
    }
    var cloakRaw = body.get("cloak_default");
    if (hasCloak && !(cloakRaw instanceof Boolean)) {
      throw new IllegalArgumentException("cloak_default must be true or false.");
    }
    var rlRaw = body.get("rl_opt_in");
    if (hasRl && !(rlRaw instanceof Boolean)) {
      throw new IllegalArgumentException("rl_opt_in must be true or false.");
    }
    var pausedRaw = body.get("agents_paused");
    if (hasPaused && !(pausedRaw instanceof Boolean)) {
      throw new IllegalArgumentException("agents_paused must be true or false.");
    }
    Long dailyBudget = null;
    if (hasDaily) {
      var dailyRaw = body.get("daily_budget_cents");
      if (!(dailyRaw instanceof Integer || dailyRaw instanceof Long)) {
        throw new IllegalArgumentException("daily_budget_cents must be an integer.");
      }
      dailyBudget = ((Number) dailyRaw).longValue();
    }
    return new UpdateServer(
        hasName,
        hasName ? optionalString(body, "name") : null,
        (Boolean) cloakRaw,
        (Boolean) rlRaw,
        dailyBudget,
        (Boolean) pausedRaw);
  }

  static String renameTerminalSession(Map<String, Object> body) {
    rejectUnknown(body, RENAME_SESSION_FIELDS);
    if (!body.containsKey("title")) {
      throw new IllegalArgumentException("title is required.");
    }
    return optionalString(body, "title");
  }

  static void requireEmpty(Map<String, Object> body) {
    rejectUnknown(body, Set.of());
  }

  static ReadChannel readChannel(Map<String, Object> body) {
    rejectUnknown(body, READ_CHANNEL_FIELDS);
    return new ReadChannel(body.containsKey("up_to") ? requireLong(body, "up_to") : null);
  }

  static MemberId memberId(Map<String, Object> body) {
    rejectUnknown(body, ID_FIELDS);
    return new MemberId(requireString(body, "id"));
  }

  static CreateThread createThread(Map<String, Object> body) {
    rejectUnknown(body, CREATE_THREAD_FIELDS);
    var visibilityRaw = optionalString(body, "visibility");
    var visibility =
        visibilityRaw == null
            ? null
            : ThreadStore.Visibility.of(visibilityRaw)
                .orElseThrow(
                    () ->
                        new IllegalArgumentException(
                            "visibility must be \"channel\" or \"restricted\"."));
    var crossChannel = JsonBody.optionalBoolean(body, "cross_channel_scope");
    var keepAlive = Boolean.TRUE.equals(JsonBody.optionalBoolean(body, "keep_alive"));
    var text =
        keepAlive && (!body.containsKey("text") || body.get("text") == null)
            ? null
            : requireString(body, "text");
    return new CreateThread(
        requireString(body, "client_id"),
        optionalString(body, "title"),
        text,
        visibility,
        optionalStringList(body, "mentions"),
        ReferenceXml.parseRequestRefs(body),
        optionalString(body, "agent"),
        optionalString(body, "runner_id"),
        Boolean.TRUE.equals(crossChannel),
        keepAlive,
        optionalString(body, "template"));
  }

  /**
   * A computer's delete: the word that confirms losing what a look at it found ({@code confirm},
   * null for none).
   */
  static String computerDelete(Map<String, Object> body) {
    rejectUnknown(body, COMPUTER_DELETE_FIELDS);
    return optionalString(body, "confirm");
  }

  static TerminalTicket terminalTicket(Map<String, Object> body) {
    rejectUnknown(body, TERMINAL_TICKET_FIELDS);
    var session = optionalString(body, "session");
    var open = body.get("open");
    if (open != null && !(open instanceof Boolean)) {
      throw new IllegalArgumentException("open must be true or false.");
    }
    if (session != null && Boolean.TRUE.equals(open)) {
      throw new IllegalArgumentException(
          "A terminal ticket attaches to a session or opens one, not both.");
    }
    if (session != null) {
      NameValidator.requireValidSessionName(session);
    }
    return new TerminalTicket(session, Boolean.TRUE.equals(open));
  }

  static ReadThread readThread(Map<String, Object> body) {
    rejectUnknown(body, READ_THREAD_FIELDS);
    return new ReadThread(requireLong(body, "seq"));
  }

  static PostMessage postMessage(Map<String, Object> body) {
    rejectUnknown(body, POST_MESSAGE_FIELDS);
    var clientId = requireString(body, "client_id");
    var text = requireString(body, "text");
    var whenRaw = body.get("when");
    if (!(whenRaw instanceof String word)) {
      throw new IllegalArgumentException(INVALID_WHEN);
    }
    var when =
        ThreadMessages.ReplyWhen.of(word)
            .orElseThrow(() -> new IllegalArgumentException(INVALID_WHEN));
    return new PostMessage(
        clientId,
        text,
        when,
        optionalStringList(body, "mentions"),
        ReferenceXml.parseRequestRefs(body));
  }

  static AnswerAsk answerAsk(Map<String, Object> body) {
    rejectUnknown(body, ANSWER_ASK_FIELDS);
    var clientId = requireString(body, "client_id");
    var editedText = optionalString(body, "edited_text");
    var replyBody = new LinkedHashMap<>(body);
    replyBody.remove("client_id");
    replyBody.remove("edited_text");
    var base = ChatAnswers.reply(replyBody);
    var reply =
        editedText == null
            ? base
            : new ChatWire.Reply(base.decision(), base.message(), base.answers(), editedText);
    return new AnswerAsk(clientId, reply);
  }

  /** Until when an inbox item is snoozed: an instant, or {@code next_reply}. */
  static InboxItem.Snooze snooze(Map<String, Object> body) {
    rejectUnknown(body, SNOOZE_FIELDS);
    var until = requireString(body, "until");
    if (NEXT_REPLY.equals(until)) {
      return new InboxItem.NextReply();
    }
    try {
      return new InboxItem.Until(DateTimeUtils.parse(until));
    } catch (DateTimeParseException e) {
      throw new IllegalArgumentException("until must be an instant or \"next_reply\".", e);
    }
  }

  static ThreadAgents.Direct direct(Map<String, Object> body) {
    rejectUnknown(body, DIRECT_FIELDS);
    var raw = body.get("direct");
    if (!(raw instanceof String word)) {
      throw new IllegalArgumentException(INVALID_DIRECT);
    }
    return ThreadAgents.Direct.of(word)
        .orElseThrow(() -> new IllegalArgumentException(INVALID_DIRECT));
  }

  static Integer limit(Map<String, String> query) {
    if (!query.containsKey("limit")) {
      return null;
    }
    try {
      return MessagingLimits.requirePageLimit(Integer.parseInt(query.get("limit")));
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException(
          "limit must be an integer between 1 and " + MessagingLimits.PAGE_MAX + ".", e);
    }
  }

  static Long beforeSeq(Map<String, String> query) {
    if (!query.containsKey("before_seq")) {
      return null;
    }
    try {
      return MessagingLimits.requirePositiveSeq(
          Long.parseLong(query.get("before_seq")), "before_seq");
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException("before_seq must be a positive integer.", e);
    }
  }

  static String before(Map<String, String> query) {
    return query.get("before");
  }

  static long after(Map<String, String> query) {
    rejectUnknownQuery(query, STEPS_QUERY);
    if (!query.containsKey("after")) {
      return 0L;
    }
    try {
      var value = Long.parseLong(query.get("after"));
      if (value < 0) {
        throw new IllegalArgumentException("after must be a non-negative integer.");
      }
      return value;
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException("after must be a non-negative integer.", e);
    }
  }

  static void rejectUnknownQuery(Map<String, String> query, Set<String> allowed) {
    for (var key : query.keySet()) {
      if (!allowed.contains(key)) {
        throw new IllegalArgumentException("Unknown query parameter '" + key + "'.");
      }
    }
  }

  static void rejectUnknown(Map<?, ?> body, Set<String> allowed) {
    for (Object key : body.keySet()) {
      if (!(key instanceof String) || !allowed.contains(key)) {
        throw new IllegalArgumentException("Unknown field '" + key + "'.");
      }
    }
  }

  static String requireString(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      throw new IllegalArgumentException(field + " is required.");
    }
    if (!(raw instanceof String value)) {
      throw new IllegalArgumentException(field + " must be a string.");
    }
    return value;
  }

  static String optionalString(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return null;
    }
    if (!(raw instanceof String value)) {
      throw new IllegalArgumentException(field + " must be a string.");
    }
    return value;
  }

  private static List<String> optionalStringList(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return List.of();
    }
    if (!(raw instanceof List<?> list)) {
      throw new IllegalArgumentException(field + " must be a list of ids.");
    }
    var ids = new ArrayList<String>(list.size());
    for (var item : list) {
      if (!(item instanceof String value)) {
        throw new IllegalArgumentException(field + " must be a list of ids.");
      }
      ids.add(value);
    }
    return List.copyOf(ids);
  }

  private static long requireLong(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw instanceof Integer || raw instanceof Long) {
      return ((Number) raw).longValue();
    }
    throw new IllegalArgumentException(field + " must be an integer.");
  }
}
