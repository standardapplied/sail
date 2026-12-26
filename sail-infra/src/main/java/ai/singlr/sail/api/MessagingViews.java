/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ChannelCandidates;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Wraps {@link StreamLog}'s single object-to-map encodings into HTTP {@link ApiResponse} envelopes
 * with {@code schema_version}, {@code 201}/{@code 200} status codes and, on every answer, the
 * {@code Seq} header its store call read.
 */
final class MessagingViews {

  private MessagingViews() {}

  static ApiResponse me(Positioned<ChannelStore.Me> positioned, long terminalsAttention) {
    var value = positioned.value();
    var person = new LinkedHashMap<String, Object>();
    person.put("id", value.person().id());
    person.put("name", value.person().name());
    if (value.person().role() != null && !value.person().role().isBlank()) {
      person.put("role", value.person().role());
    }
    var body = new LinkedHashMap<String, Object>();
    body.put("person", person);
    body.put(
        "server",
        MessagingObjects.serverObject(
            value.serverId(),
            value.serverName(),
            value.serverLogoEtag(),
            value.serverCloakDefault(),
            value.serverRlOptIn(),
            value.serverDailyBudgetCents(),
            value.serverAgentsPaused(),
            value.serverDailySpentCents()));
    body.put("channels", value.channels().stream().map(MessagingObjects::channelObject).toList());
    body.put("inbox_open", value.inboxOpen());
    body.put("inbox_needs_you", value.inboxNeedsYou());
    var badgeCount = value.inboxNeedsYou() + Math.max(0L, terminalsAttention);
    if (badgeCount > 0L) {
      body.put("badge_count", badgeCount);
    }
    body.put("tasks_open", value.tasksOpen());
    body.put("running", value.running());
    body.put("running_turns", value.runningTurns());
    body.put("unread_threads", value.unreadThreads());
    return positioned(body, positioned.seq());
  }

  static ApiResponse channelRead(Positioned<ChannelStore.ChannelRead> positioned) {
    var read = positioned.value();
    return positioned(
        MessagingObjects.channelReadObject(read.channel(), read.upTo()), positioned.seq());
  }

  static ApiResponse channel(Created<ChannelStore.Channel> result) {
    return created(MessagingObjects.channelObject(result.value()), result);
  }

  static ApiResponse candidates(Positioned<List<ChannelCandidates.Candidate>> positioned) {
    return positioned(
        Map.of(
            "candidates",
            positioned.value().stream().map(MessagingObjects::candidateObject).toList()),
        positioned.seq());
  }

  static ApiResponse member(Created<ChannelStore.Member> result) {
    return created(MessagingObjects.memberObject(result.value()), result);
  }

  static ApiResponse memberRemoved(long seq) {
    return at(ApiResponse.noContent(), seq);
  }

  static ApiResponse threads(Positioned<ThreadStore.ThreadPage> positioned) {
    var page = positioned.value();
    var body = new LinkedHashMap<String, Object>();
    body.put(
        "threads",
        page.threads().stream()
            .map(thread -> MessagingObjects.threadObject(thread, true))
            .toList());
    page.nextToken().ifPresent(next -> body.put("next", next));
    return positioned(body, positioned.seq());
  }

  static ApiResponse thread(Positioned<ThreadStore.Thread> positioned) {
    return positioned(MessagingObjects.threadObject(positioned.value(), true), positioned.seq());
  }

  static ApiResponse threadDetail(
      Map<String, Object> body, Map<String, Object> turnExtra, long seq) {
    if (!turnExtra.isEmpty() && body.get("turn") instanceof Map<?, ?> rawTurn) {
      @SuppressWarnings("unchecked")
      var turn = (Map<String, Object>) rawTurn;
      turn.putAll(turnExtra);
    }
    return positioned(body, seq);
  }

  static ApiResponse thread(ChannelStore.Flagged<Created<ThreadStore.Thread>> started) {
    var result = started.answer();
    return created(flagged(MessagingObjects.threadObject(result.value(), true), started), result);
  }

  static ApiResponse threadRead(Positioned<ChannelStore.ThreadRead> positioned) {
    return positioned(MessagingObjects.threadReadObject(positioned.value()), positioned.seq());
  }

  static ApiResponse messages(Positioned<ThreadMessages.MessagePage> positioned) {
    var page = positioned.value();
    var body = new LinkedHashMap<String, Object>();
    body.put("messages", page.messages().stream().map(MessagingObjects::messageObject).toList());
    body.put("last_read_seq", page.lastReadSeq());
    return positioned(body, positioned.seq());
  }

  static ApiResponse message(ChannelStore.Flagged<Created<ThreadMessages.Message>> posted) {
    var result = posted.answer();
    return created(flagged(MessagingObjects.messageObject(result.value()), posted), result);
  }

  private static Map<String, Object> flagged(
      Map<String, Object> object, ChannelStore.Flagged<?> flagged) {
    return MessagingObjects.withChannel(object, flagged.channelId(), flagged.unread());
  }

  static ApiResponse steps(ThreadTurns.Steps steps) {
    var body = new LinkedHashMap<String, Object>();
    body.put("items", steps.items());
    if (steps.next() != null) {
      body.put("next", steps.next());
    }
    return positioned(body, steps.seq());
  }

  static ApiResponse computer(Positioned<Map<String, Object>> positioned) {
    return positioned(new LinkedHashMap<>(positioned.value()), positioned.seq());
  }

  /**
   * A thread's computer's start, stop or delete begun ({@code 202}), or found as asked already
   * ({@code 200}): {@code { thread_id, computer }}.
   */
  static ApiResponse computerBegun(String threadId, Positioned<ComputerStore.Begun> started) {
    var body = new LinkedHashMap<String, Object>();
    body.put("thread_id", threadId);
    body.put("computer", MessagingObjects.computerObject(started.value().computer()));
    var answer =
        started.value().begun()
            ? new ApiResponse(202, ApiJson.withSchema(body))
            : ApiResponse.ok(body);
    return at(answer, started.seq());
  }

  static ApiResponse ticket(ThreadComputers.Ticket ticket) {
    return at(ApiResponse.created(ticket.toMap()), ticket.seq());
  }

  static ApiResponse positioned(Map<String, Object> body, long seq) {
    return at(ApiResponse.ok(body), seq);
  }

  static ApiResponse created(Map<String, Object> body, Created<?> result) {
    return at(result.created() ? ApiResponse.created(body) : ApiResponse.ok(body), result.seq());
  }

  /** The stream sequence header stamped on messaging responses. */
  static final String SEQ_HEADER = "Seq";

  static ApiResponse at(ApiResponse response, long seq) {
    return response.withHeader(SEQ_HEADER, Long.toString(seq));
  }
}
