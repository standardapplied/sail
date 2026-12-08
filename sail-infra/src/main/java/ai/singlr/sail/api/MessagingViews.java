/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Wraps {@link StreamLog}'s single object-to-map encodings into HTTP {@link ApiResponse} envelopes
 * with {@code schema_version}, {@code 201}/{@code 200} status codes and {@code Seq} headers.
 */
final class MessagingViews {

  private MessagingViews() {}

  static ApiResponse me(Positioned<ChannelStore.Me> positioned) {
    var value = positioned.value();
    var person = new LinkedHashMap<String, Object>();
    person.put("id", value.person().id());
    person.put("name", value.person().name());
    var body = new LinkedHashMap<String, Object>();
    body.put("person", person);
    body.put("server", Map.of("id", value.serverId()));
    body.put("channels", value.channels().stream().map(StreamLog::channelObject).toList());
    body.put("inbox_open", value.inboxOpen());
    return positioned(body, positioned.seq());
  }

  static ApiResponse channel(ChannelStore.Channel channel) {
    return ApiResponse.ok(StreamLog.channelObject(channel));
  }

  static ApiResponse channel(Created<ChannelStore.Channel> result) {
    return created(StreamLog.channelObject(result.value()), result.created());
  }

  static ApiResponse members(Positioned<List<ChannelStore.Member>> positioned) {
    return positioned(
        Map.of("members", positioned.value().stream().map(StreamLog::memberObject).toList()),
        positioned.seq());
  }

  static ApiResponse member(Created<ChannelStore.Member> result) {
    return created(StreamLog.memberObject(result.value()), result.created());
  }

  static ApiResponse threads(Positioned<ThreadStore.ThreadPage> positioned) {
    var page = positioned.value();
    var body = new LinkedHashMap<String, Object>();
    body.put(
        "threads",
        page.threads().stream().map(thread -> StreamLog.threadObject(thread, true)).toList());
    page.nextToken().ifPresent(next -> body.put("next", next));
    return positioned(body, positioned.seq());
  }

  static ApiResponse thread(Positioned<ThreadStore.Thread> positioned) {
    return positioned(StreamLog.threadObject(positioned.value(), true), positioned.seq());
  }

  static ApiResponse thread(ThreadStore.Thread thread) {
    return ApiResponse.ok(StreamLog.threadObject(thread, true));
  }

  static ApiResponse thread(Created<ThreadStore.Thread> result) {
    return created(StreamLog.threadObject(result.value(), true), result.created());
  }

  static ApiResponse messages(Positioned<List<ThreadStore.Message>> positioned) {
    return positioned(
        Map.of("messages", positioned.value().stream().map(StreamLog::messageObject).toList()),
        positioned.seq());
  }

  static ApiResponse message(Created<ThreadStore.Message> result) {
    return created(StreamLog.messageObject(result.value()), result.created());
  }

  private static ApiResponse positioned(Map<String, Object> body, long seq) {
    return ApiResponse.ok(body).withHeader(ChangeFeed.SEQ_HEADER, Long.toString(seq));
  }

  private static ApiResponse created(Map<String, Object> body, boolean created) {
    return created ? ApiResponse.created(body) : ApiResponse.ok(body);
  }
}
